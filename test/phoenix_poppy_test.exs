defmodule PhoenixPoppyTest do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn

  @shop [organization: [name: "Shop", domain: "shop.example"]]
  @discovery "/.well-known/poppy.json"
  @resource "/.well-known/oauth-protected-resource"
  @issuer "https://accounts.example"

  test "leave other requests, including app-owned OAuth metadata, untouched" do
    for path <- ["/", @discovery <> "/", @resource, @resource <> "/api", "/assets/shop.js"],
        options <- [[], [oauth: [issuer: @issuer], manage_oauth_route: false]] do
      request = conn(:get, "https://shop.example" <> path)
      assert PhoenixPoppy.call(request, PhoenixPoppy.init(@shop ++ options)) == request
    end
  end

  test "explicit absence takes precedence over a catch-all" do
    config = PhoenixPoppy.init(@shop ++ [manage_oauth_route: true])

    for method <- [:get, :head] do
      response = conn(method, "https://shop.example" <> @resource) |> PhoenixPoppy.call(config)
      assert response.halted and response.status == 404
      assert get_resp_header(response, "cache-control") == ["no-store"]
      assert response.resp_body == if(method == :head, do: "", else: ~s({"error":"not_found"}))
    end
  end

  test "select only configured authorities and preserve CORS" do
    config =
      PhoenixPoppy.init(
        @shop ++
          [
            hosts: ["SHOP.EXAMPLE", "second.example:8443"],
            oauth: [issuer: @issuer, disabled: true, scopes_supported: []]
          ]
      )

    for {host, canonical} <- [
          {"Shop.example:443", "shop.example"},
          {"SECOND.example:8443", "second.example:8443"}
        ],
        path <- [@discovery, @resource] do
      response =
        conn(:get, "https://#{host}#{path}")
        |> Map.put(:req_headers, [{"host", host}])
        |> put_req_header("x-forwarded-host", "preview.example")
        |> put_resp_header("vary", "Origin")
        |> put_resp_header("access-control-allow-origin", "*")
        |> PhoenixPoppy.call(config)

      assert response.halted and response.status == 200
      assert get_resp_header(response, "vary") == ["Origin, Host"]
      assert get_resp_header(response, "access-control-allow-origin") == ["*"]
      assert get_resp_header(response, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(response, "content-type") == ["application/json; charset=utf-8"]
      doc = Jason.decode!(response.resp_body)

      if path == @discovery do
        assert doc["organization"]["domain"] == canonical
        assert doc["auth"] == %{"disabled" => true, "issuer" => @issuer}
      else
        assert doc == %{
                 "resource" => "https://" <> canonical,
                 "authorization_servers" => [@issuer]
               }
      end

      head = conn(:head, "https://#{host}#{path}") |> PhoenixPoppy.call(config)
      assert head.status == 200 and head.resp_body == ""
      assert get_resp_header(head, "cache-control") == get_resp_header(response, "cache-control")
    end
  end

  test "reject duplicate, mismatched or malformed raw Host even after adapter normalization" do
    config = PhoenixPoppy.init(@shop ++ [oauth: [issuer: @issuer]])

    for host <- [
          "shop.example:443:443",
          "shop.example:",
          "shop.example:0443",
          "preview.example",
          "",
          "shop.example,other.example",
          "shop.example"
        ],
        path <- [@discovery, @resource] do
      request = conn(:get, "https://shop.example" <> path)

      headers =
        if host == "shop.example", do: [{"host", host}, {"host", host}], else: [{"host", host}]

      response =
        %{request | req_headers: headers}
        |> put_req_header("x-forwarded-host", "shop.example")
        |> prepend_resp_headers([
          {"cdn-cache-control", "public"},
          {"cdn-cache-control", "max-age=1200"},
          {"cache-control", "public"}
        ])
        |> PhoenixPoppy.call(config)

      assert response.halted and response.status == 404
      assert get_resp_header(response, "cache-control") == ["no-store"]
      assert get_resp_header(response, "cdn-cache-control") == []
    end
  end

  test "only GET and HEAD can read either document" do
    config = PhoenixPoppy.init(@shop ++ [oauth: [issuer: @issuer]])

    for path <- [@discovery, @resource], method <- ~w(POST PUT DELETE OPTIONS TRACE get) do
      response =
        conn(:get, "https://shop.example" <> path)
        |> Map.put(:method, method)
        |> PhoenixPoppy.call(config)

      assert response.halted and response.status == 405
      assert get_resp_header(response, "allow") == ["GET, HEAD"]
      assert get_resp_header(response, "cache-control") == ["no-store"]
    end
  end

  test "evaluate If-Match before If-None-Match only on published GET and HEAD requests" do
    config = PhoenixPoppy.init(@shop ++ [oauth: [issuer: @issuer]])

    for path <- [@discovery, @resource],
        method <- [:get, :head],
        {headers, status} <- [
          {[{"if-match", "*"}], 200},
          {[{"if-match", ~s("old")}], 412},
          {[{"if-none-match", ~s("old")}], 200},
          {[{"if-none-match", "*"}], 304},
          {[{"if-match", "*"}, {"if-none-match", "*"}], 304},
          {[{"if-match", ~s("old")}, {"if-none-match", "*"}], 412}
        ] do
      response =
        conn(method, "https://shop.example" <> path)
        |> merge_req_headers(headers)
        |> put_resp_header("vary", "Origin")
        |> put_resp_header("etag", ~s("old"))
        |> PhoenixPoppy.call(config)

      assert response.halted and response.status == status
      if status == 304 or method == :head, do: assert(response.resp_body == "")
      assert get_resp_header(response, "vary") == ["Origin, Host"]
      assert get_resp_header(response, "etag") == []

      assert get_resp_header(response, "cache-control") ==
               if(status == 412, do: ["no-store"], else: ["public, max-age=300"])
    end

    for {method, host, status} <- [{:post, "shop.example", 405}, {:get, "other.example", 404}] do
      response =
        conn(method, "https://#{host}#{@discovery}")
        |> put_req_header("if-match", ~s("old"))
        |> PhoenixPoppy.call(config)

      assert response.status == status
    end
  end

  test "explicit HTTP ports are significant and wildcard Vary survives cache cleanup" do
    headers =
      ~w(cdn-cache-control netlify-cdn-cache-control vercel-cdn-cache-control cloudflare-cdn-cache-control surrogate-control)

    request =
      conn(:get, "http://shop.example" <> @discovery)
      |> Map.put(:req_headers, [{"host", "shop.example:80"}])
      |> put_resp_header("vary", "*")
      |> prepend_resp_headers(Enum.map(headers, &{&1, "max-age=60"}))

    response = PhoenixPoppy.call(request, PhoenixPoppy.init(@shop))
    assert response.status == 404
    for key <- headers, do: assert(get_resp_header(response, key) == [])
    assert get_resp_header(response, "vary") == ["*"]
    config = PhoenixPoppy.init(@shop ++ [hosts: ["shop.example:80"]])
    assert PhoenixPoppy.call(request, config).status == 200
  end

  test "use the adapter authority without a redundant Host header" do
    response =
      conn(:get, "http://shop.example:443" <> @discovery)
      |> put_resp_header("vary", "Origin, Host")
      |> PhoenixPoppy.call(PhoenixPoppy.init(@shop))

    assert response.status == 200
    assert get_resp_header(response, "vary") == ["Origin, Host"]
  end

  test "forwarding headers cannot select a document on a headerless adapter request" do
    config = PhoenixPoppy.init(@shop ++ [hosts: ["shop.example:8443"]])

    for {authority, status} <- [
          {"shop.example:8443", 200},
          {"preview.example", 404},
          {"shop.example", 404}
        ] do
      request =
        conn(:get, "https://#{authority}" <> @discovery)
        |> put_req_header("x-forwarded-host", "shop.example")
        |> put_req_header("x-forwarded-port", "8443")

      assert get_req_header(request, "host") == []
      assert PhoenixPoppy.call(request, config).status == status
    end
  end
end
