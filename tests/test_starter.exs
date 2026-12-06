Mix.install([{:yaml_elixir, "~> 2.9"}])
ExUnit.start()

defmodule StarterTest do
  use ExUnit.Case
  @root Path.expand("..", __DIR__)

  test "Compose のサービスと安全な既定値" do
    compose = YamlElixir.read_from_file!(Path.join(@root, "docker-compose.yml"))
    services = compose["services"]
    assert Map.keys(services) |> Enum.sort() == ~w(db livebook web)
    assert services["livebook"]["profiles"] == ["livebook"]
    refute Map.has_key?(compose, "version")
    refute Map.has_key?(services["web"], "links")
    assert services["web"]["depends_on"]["db"]["condition"] == "service_healthy"
    assert Enum.join(services["db"]["healthcheck"]["test"], " ") =~ "pg_isready"
    refute Map.has_key?(services["db"], "ports")
    for name <- ~w(web livebook), port <- services[name]["ports"], do: assert(String.starts_with?(port, "127.0.0.1:"))
    env = services["livebook"]["environment"]
    refute Map.has_key?(env, "LIVEBOOK_TOKEN_ENABLED")
    refute Map.has_key?(env, "LIVEBOOK_PASSWORD")
    assert env["LIVEBOOK_DEFAULT_RUNTIME"] =~ "attached:phoenix@web.phoenix.test"
    assert "web.phoenix.test" in services["web"]["networks"]["default"]["aliases"]
    dockerfile = File.read!(Path.join(@root, "Dockerfile"))
    for text <- ["USER developer", "MIX_DEPS_PATH=/cache/deps", "MIX_BUILD_ROOT=/cache/_build"], do: assert(dockerfile =~ text)
    for volume <- ["mix_deps:/cache/deps", "mix_build:/cache/_build", ".:/workspace"], do: assert(volume in services["web"]["volumes"])
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "starter-test-#{System.unique_integer([:positive])}")
    root = Path.join(dir, "repo")
    bin = Path.join(dir, "fake_bin")
    File.mkdir_p!(Path.join(root, "bin"))
    File.mkdir_p!(bin)
    for name <- ["bin/new", "bin/setup", ".env.example"], do: File.cp!(Path.join(@root, name), Path.join(root, name))
    File.write!(Path.join(bin, "docker"), """
    #!/bin/sh
    printf '%s\\n' "$*" >> "$DOCKER_LOG"
    case " $* " in
      *' mix phx.new app '*)
        mkdir -p app/config
        printf '%s\\n' 'import Config' > app/config/dev.exs
        printf '%s\\n' 'import Config' > app/config/test.exs ;;
    esac
    """)
    File.write!(Path.join(bin, "id"), "#!/bin/sh\ncase \"$1\" in -u) echo 1001 ;; -g) echo 1002 ;; *) exit 2 ;; esac\n")
    for name <- ~w(docker id), do: File.chmod!(Path.join(bin, name), 0o755)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{root: root, log: Path.join(dir, "docker.log"), env: [{"PATH", bin <> ":" <> System.get_env("PATH")}, {"DOCKER_LOG", Path.join(dir, "docker.log")}]}
  end

  defp call(ctx, script, args \\ []), do: System.cmd(Path.join([ctx.root, "bin", script]), args, cd: ctx.root, env: ctx.env, stderr_to_stdout: true)

  test "setup は秘密情報を生成し、既存ファイルを保持する", ctx do
    {_, 0} = call(ctx, "setup")
    path = Path.join(ctx.root, ".env")
    contents = File.read!(path)
    assert contents =~ "APP_UID=1001"
    assert contents =~ "APP_GID=1002"
    refute contents =~ "replace_with_random_local_password"
    refute contents =~ "replace_with_random_local_cookie"
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    {_, 0} = call(ctx, "setup")
    assert File.read!(path) == contents
  end

  test "アプリと Docker 設定を生成する", ctx do
    {_, 0} = call(ctx, "new", ["hello_phoenix"])
    config = Path.join([ctx.root, "app", "config"])
    assert File.read!(Path.join(config, "dev.exs")) =~ ~s(import_config "docker.exs")
    assert File.read!(Path.join(config, "test.exs")) =~ ~s(import_config "docker_test.exs")
    docker = File.read!(Path.join(config, "docker.exs"))
    assert docker =~ "config :hello_phoenix, HelloPhoenix.Repo"
    assert docker =~ "HelloPhoenixWeb.Endpoint"
    assert File.read_link!(Path.join(ctx.root, "app/deps")) == "/cache/deps"
    assert File.read_link!(Path.join(ctx.root, "app/_build")) == "/cache/_build"
    calls = File.read!(ctx.log)
    for expected <- ["compose build web", "--no-deps --workdir /workspace web mix phx.new app --app hello_phoenix --module HelloPhoenix --no-install", "compose run --rm web mix setup"], do: assert(calls =~ expected)
  end

  test "既存アプリと不正な名前を拒否する", ctx do
    for name <- ["BadName", "foo-bar", "../foo", "foo__bar", "9wrong", "a_", "foo;rm"] do
      {_, 2} = call(ctx, "new", [name])
    end
    File.mkdir!(Path.join(ctx.root, "app"))
    {_, status} = call(ctx, "new", ["hello_phoenix"])
    assert status != 0
    refute File.exists?(ctx.log)
  end
end
