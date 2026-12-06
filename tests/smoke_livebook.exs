# 起動済みの Livebook と smoke_app を検証します。
root = Path.expand("..", __DIR__)
compose = fn args ->
  {output, status} = System.cmd("docker", ["compose" | args], cd: root, stderr_to_stdout: true)
  if status != 0, do: raise("docker compose failed (#{status})")
  output
end

config = compose.(["--profile", "livebook", "config", "--format", "json"]) |> JSON.decode!()
port = Enum.find(config["services"]["livebook"]["ports"], &(&1["target"] == 8080))["published"]
base = "http://127.0.0.1:#{port}"
:inets.start()
request = fn path, cookie ->
  headers = if cookie, do: [{~c"cookie", String.to_charlist(cookie)}], else: []
  :httpc.request(:get, {String.to_charlist(base <> path), headers}, [autoredirect: false, timeout: 5000], body_format: :binary)
end
follow = fn path, cookie ->
  Enum.reduce_while(1..10, {path, cookie}, fn _, {current, session} ->
    {:ok, {{_, status, _}, headers, body}} = request.(current, session)
    cookies = for {~c"set-cookie", value} <- headers, do: value |> to_string() |> String.split(";") |> hd()
    session = if cookies == [], do: session, else: Enum.join(cookies, "; ")
    location = Enum.find_value(headers, fn {key, value} -> if key == ~c"location", do: to_string(value) end)
    if status in 300..399 and location do
      uri = URI.parse(location)
      next = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")
      {:cont, {next, session}}
    else
      {:halt, {current, session, body}}
    end
  end)
end

result = Enum.reduce_while(1..40, nil, fn attempt, _ ->
  try do
    {:halt, follow.("/", nil)}
  rescue
    error -> if attempt == 40, do: reraise(error, __STACKTRACE__), else: (Process.sleep(3000); {:cont, nil})
  end
end)
{"/authenticate", _, _} = result
{"/authenticate", _, _} = follow.("/?token=invalid-smoke-token", nil)
logs = compose.(["logs", "--no-color", "livebook"])
tokens = Regex.scan(~r/[?&]token=([A-Za-z0-9_-]+)/, logs, capture: :all_but_first)
if tokens == [], do: raise("Livebook did not log a login token")
token = tokens |> List.last() |> hd()
{"/", cookie, body} = follow.("/?" <> URI.encode_query(%{"token" => token}), nil)
if !String.contains?(body, "Livebook") or !cookie, do: raise("Token login failed")
{"/", _, _} = follow.("/", cookie)
IO.puts("Livebook rejects guests/invalid tokens and accepts its generated token")
{_, status} = System.cmd("sh", ["-c", "docker compose exec -T livebook elixir -pa '/app/lib/*/ebin' -e 'Code.eval_string(IO.read(:stdio, :eof))' < tests/livebook_runtime.exs"], cd: root, into: IO.stream(:stdio, :line))
if status != 0, do: raise("Livebook runtime check failed")
