ExUnit.start()

defmodule JustfileTest do
  use ExUnit.Case

  @root Path.expand("..", __DIR__)
  @just System.find_executable("just")
  @moduletag skip: is_nil(@just) && "just が未導入です"

  setup do
    dir = Path.join(System.tmp_dir!(), "just-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "bin"))
    File.mkdir_p!(Path.join(dir, "subdir"))
    File.cp!(Path.join(@root, "justfile"), Path.join(dir, "justfile"))
    recorder = """
    #!/bin/sh
    pwd > "$CALL_LOG"
    printf '%s\\n' "$@" >> "$CALL_LOG"
    exit "${COMMAND_EXIT:-0}"
    """
    for name <- ~w(docker new setup) do
      path = Path.join([dir, "bin", name])
      File.write!(path, recorder)
      File.chmod!(path, 0o755)
    end
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, log: Path.join(dir, "calls"), env: [{"PATH", Path.join(dir, "bin") <> ":" <> System.get_env("PATH")}, {"CALL_LOG", Path.join(dir, "calls")}]}
  end

  defp run_just(ctx, args, extra \\ []) do
    System.cmd(@just, args, cd: Path.join(ctx.dir, "subdir"), env: extra ++ ctx.env, stderr_to_stdout: true)
  end

  test "既定のコマンドは一覧を表示する", ctx do
    {output, 0} = run_just(ctx, [])
    assert output =~ "new name"
    assert output =~ "ボリュームは保持"
    refute File.exists?(ctx.log)
  end

  test "引数をそのまま渡す", ctx do
    name = "bad'; touch injected; $(touch injected); #"
    {_, 0} = run_just(ctx, ["new", name])
    assert File.read!(ctx.log) == "#{ctx.dir}\n#{name}\n"
    refute File.exists?(Path.join(ctx.dir, "injected"))
  end

  test "test と down の引数", ctx do
    for {recipe, args} <- [{"test", ~w(compose run --rm -e MIX_ENV=test web mix test)}, {"down", ~w(compose --profile livebook down)}] do
      {_, 0} = run_just(ctx, [recipe])
      assert File.read!(ctx.log) == Enum.join([ctx.dir | args], "\n") <> "\n"
    end
  end

  test "setup の失敗を伝える", ctx do
    {_, status} = run_just(ctx, ["setup"], [{"COMMAND_EXIT", "23"}])
    assert status != 0
  end
end
