defmodule PhoenixPoppy.EndpointTest do
  use ExUnit.Case

  defmodule Router do
    use Plug.Router
    plug(:match)
    plug(:dispatch)

    get "/.well-known/oauth-protected-resource" do
      send_resp(conn, 200, "app metadata")
    end

    match _ do
      send_resp(conn, 200, "app shell")
    end
  end

  defmodule Endpoint do
    use Phoenix.Endpoint, otp_app: :phoenix_poppy
    plug(PhoenixPoppy, organization: [name: "Shop", domain: "shop.example"])
    plug(Plug.Static, at: "/static", from: __DIR__, only: ["test_helper.exs"])
    plug(Router)
  end

  @tag capture_log: true
  test "Bandit serves the Phoenix endpoint ahead of static files and the router" do
    start_supervised!(
      {Endpoint,
       server: true, adapter: Bandit.PhoenixAdapter, http: [ip: {127, 0, 0, 1}, port: 0]}
    )

    {:ok, {_, port}} = Endpoint.server_info(:http)
    assert {200, body} = get(port, "/.well-known/poppy.json")

    assert Jason.decode!(body) == %{
             "organization" => %{"name" => "Shop", "domain" => "shop.example"},
             "protocol_version" => "1.0",
             "web" => %{}
           }

    assert {404, _} = get(port, "/.well-known/poppy.json", "preview.example")
    assert {200, "app metadata"} = get(port, "/.well-known/oauth-protected-resource")
    assert {200, "app shell"} = get(port, "/shop")
    assert {200, contents} = get(port, "/static/test_helper.exs")
    assert contents == File.read!(Path.join(__DIR__, "test_helper.exs"))
  end

  defp get(port, path, host \\ "shop.example") do
    request = {~c"http://127.0.0.1:#{port}#{path}", [{~c"host", to_charlist(host)}]}

    {:ok, {{_, status, _}, _, body}} =
      :httpc.request(:get, request, [timeout: 5000], body_format: :binary)

    {status, body}
  end
end
