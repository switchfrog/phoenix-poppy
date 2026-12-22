defmodule PhoenixPoppy.ConfigTest do
  use ExUnit.Case, async: true

  path = System.get_env("POPPY_VECTORS", "../poppy-conformance/vectors/config-vectors.json")
  @external_resource path
  %{"version" => 1, "protocol_version" => "1.0", "vectors" => vectors} =
    path |> File.read!() |> Jason.decode!()

  true = length(vectors) >= 50

  for vector <- vectors do
    %{"id" => id, "config" => options, "valid" => valid} = vector
    true = is_boolean(valid)
    @tag :conformance
    test "Poppy 1.0: #{id}" do
      options = unquote(Macro.escape(options))

      if unquote(valid) do
        assert %PhoenixPoppy.Config{} = PhoenixPoppy.init(options)
      else
        assert_raise ArgumentError, fn -> PhoenixPoppy.init(options) end
      end
    end
  end

  @shop [organization: [name: "Shop", domain: "shop.example"]]
  @issuer "https://auth.example"
  @protocol [type: "poppy", endpoint: "https://shop.example/chat", description: "Returns"]
  @extension %{
    version: "1",
    scopes: ["read"],
    fields: [%{name: "code", label: "Code", secret: true}]
  }

  test "reject ambiguous hosts and URLs at initialization" do
    for host <-
          ~w(999.999.999.999 0177.0.0.1 0.0.0.0 127.1 127.0.0.0x1 127.0.0.01 shop-.example shop.example:443:443 shop.example: shop.example:0443 shop.example:+80) do
      assert_raise ArgumentError, fn -> PhoenixPoppy.init(@shop ++ [hosts: [host]]) end

      assert_raise ArgumentError, fn ->
        PhoenixPoppy.init(@shop ++ [tasks: [endpoint: "https://#{host}/tasks"]])
      end
    end

    for suffix <- [":443", ":080", "?", "#", "/a%zz", "/bad path", "/path\n", "/\\wrong"] do
      assert_raise ArgumentError, fn ->
        PhoenixPoppy.init(@shop ++ [oauth: [issuer: @issuer <> suffix]])
      end
    end

    assert_raise ArgumentError, fn ->
      PhoenixPoppy.init(
        @shop ++ [apis: [[type: "mcp", url: "https://shop.example/mcp#id", description: "Store"]]]
      )
    end
  end

  test "enforce DNS label and host limits without excluding the boundary" do
    label = String.duplicate("a", 63)
    host = Enum.join([label, label, label, String.duplicate("b", 61)], ".")
    assert Map.has_key?(PhoenixPoppy.init(@shop ++ [hosts: [host]]).discovery, host)

    for invalid <- [host <> "b", label <> "a.example"] do
      assert_raise ArgumentError, fn -> PhoenixPoppy.init(@shop ++ [hosts: [invalid]]) end
    end
  end

  test "explain malformed options without printing their values" do
    for {options, message} <- [
          {[host: "shop.example"], ~r/unexpected option "host"/},
          {[hosts: ["a.example"], hosts: ["b.example"]], ~r/duplicate key "hosts"/},
          {[web: []], ~r/use %\{\}/},
          {[web: [disabled: :yes]], ~r/strings for atom/},
          {[hosts: ["shop.example" | :bad]], ~r/proper list/},
          {[oauth: [issuer: @issuer <> "?x"]], ~r/oauth.issuer.*query/}
        ] do
      assert_raise ArgumentError, message, fn -> PhoenixPoppy.init(@shop ++ options) end
    end
  end

  test "supported versions link to another document on the sole serving host" do
    url = "https://SHOP.example/next"
    versions = [supported_versions: %{"1.1" => url}]
    assert PhoenixPoppy.init(@shop ++ versions ++ [hosts: ["SHOP.example", "shop.example"]])

    for options <- [
          [supported_versions: %{"v1" => url}],
          versions ++ [hosts: ["shop.example", "second.example"]],
          [supported_versions: %{"1.1" => "https://shop.example/.well-known/poppy.json"}],
          [
            supported_versions: %{"1.1" => "https://shop.example/other/../.well-known/poppy.json"}
          ],
          [supported_versions: %{"1.1" => "https://SHOP.example/.well-known/poppy.json?v=1.1"}]
        ] do
      assert_raise ArgumentError, fn -> PhoenixPoppy.init(@shop ++ options) end
    end
  end

  test "reject malformed OAuth scopes, hints and metadata" do
    for fields <- [
          [disabled: "true"],
          [scopes_supported: "read"],
          [scopes: %{"bad token" => "Read"}],
          [scopes: %{read: "\uFEFF"}],
          [scope_hints: %{read: %{changes: "none"}}],
          [scope_hints: %{read: %{changes: "none", personal_data: 0}}],
          [scope_hints: %{"bad token" => %{changes: "none", personal_data: true}}]
        ] do
      assert_raise ArgumentError, fn ->
        PhoenixPoppy.init(@shop ++ [oauth: [issuer: @issuer] ++ fields])
      end
    end
  end

  test "require a typed agent with an HTTPS endpoint and protocol-specific access" do
    for fields <- [
          [type: ""],
          [description: " "],
          [endpoint: "http://shop.example/chat"],
          [access: "everyone"],
          [type: "other", access: "session"]
        ] do
      protocol = Keyword.merge(@protocol, fields)

      assert_raise ArgumentError, fn ->
        PhoenixPoppy.init(@shop ++ [agent: [protocols: [protocol]]])
      end
    end
  end

  test "extension names, versions and endpoints must be usable on the wire" do
    for extensions <- [
          %{"bad..example/shop" => [%{version: "1"}]},
          %{"shop.example:8080/a" => [%{version: "1"}]},
          %{"shop.example/a" => []},
          %{"shop.example/a" => [%{version: "Ω\n"}]},
          %{"shop.example/a" => [%{version: "01"}]},
          %{"shop.example/a" => [%{version: "1 "}]},
          %{"links" => [%{}]},
          %{"links" => [%{version: "1", endpoint: "http://shop.example/links"}]},
          %{"operations" => [%{version: "1", endpoint: "https://shop.example/join"}]}
        ] do
      assert_raise ArgumentError, fn -> PhoenixPoppy.init(@shop ++ [extensions: extensions]) end
    end

    opts = @shop ++ [oauth: [issuer: @issuer]]

    for version <- [1, "0", "01", "1.0", " 1", "1 ", "1\n", "v1", "Ω\n"] do
      assert_raise ArgumentError, ~r/extensions.version/, fn ->
        PhoenixPoppy.init(opts ++ [extensions: %{"mediated-sign-in" => [%{version: version}]}])
      end
    end

    assert PhoenixPoppy.init(
             opts ++
               [
                 extensions: %{
                   "mediated-sign-in" => [%{version: "2"}],
                   "shop.example/cards" => [%{version: "beta 2"}]
                 }
               ]
           )

    assert PhoenixPoppy.init(
             @shop ++
               [
                 web: [browser_session_endpoint: "https://shop.example/join"],
                 extensions: [
                   operations: [[version: "1", endpoint: "https://shop.example/operations"]]
                 ]
               ]
           )
  end

  test "reject unknown, duplicate and incorrectly typed options" do
    for options <- [
          [hosts: []],
          [host: "shop.example"],
          [hosts: ["shop.example"], hosts: []],
          [manage_oauth_route: "false"],
          [oauth: nil],
          [oauth: [issuer: @issuer, scopes: %{nil => "Read"}]],
          [web: []],
          [web: [disabled: 0]],
          [oauth: %{"issuer" => @issuer, issuer: @issuer}],
          [
            oauth: [
              issuer: @issuer,
              scope_hints: %{read: %{changes: "unknown", personal_data: false}}
            ]
          ],
          [supported_versions: %{"1.0" => "https://shop.example/other"}],
          [supported_versions: %{"1.1" => "https://other.example/docs"}],
          [web: [browser_session_endpoint: "https://shop.example/join?foo"]],
          [agent: [protocols: []]],
          [agent: [protocols: [@protocol ++ [access: "signed_in"]]]],
          [extensions: %{"unknown" => [%{version: "1"}]}],
          [extensions: %{"browser-control" => [%{version: "1"}]}],
          [extensions: %{"mediated-sign-in" => [@extension]}]
        ] do
      assert_raise ArgumentError, fn -> PhoenixPoppy.init(@shop ++ options) end
    end
  end

  test "UCP Ask must point to the serving host's profile and advertise the extension" do
    protocol = [
      type: "ucp",
      endpoint: "https://Shop.EXAMPLE/.well-known/ucp",
      description: "Orders"
    ]

    agent = [agent: [protocols: [protocol]]]
    extension = [extensions: [ucp: [[version: "1"]]]]
    assert %PhoenixPoppy.Config{} = PhoenixPoppy.init(@shop ++ agent ++ extension)
    assert_raise ArgumentError, fn -> PhoenixPoppy.init(@shop ++ agent) end

    assert_raise ArgumentError, fn ->
      PhoenixPoppy.init(@shop ++ agent ++ extension ++ [hosts: ["shop.example", "other.example"]])
    end

    for url <- [
          "https://other.example/.well-known/ucp",
          "https://shop.example/chat",
          "https://shop.example/.well-known/UCP",
          "https://shop.example/.well-known/ucp?x"
        ] do
      assert_raise ArgumentError, fn ->
        PhoenixPoppy.init(
          @shop ++ extension ++ [agent: [protocols: [Keyword.put(protocol, :endpoint, url)]]]
        )
      end
    end
  end

  test "disabled sign-in cannot advertise signed-in access or mediated sign-in" do
    options = @shop ++ [oauth: [issuer: @issuer, disabled: true]]

    assert_raise ArgumentError, fn ->
      PhoenixPoppy.init(options ++ [agent: [protocols: [@protocol ++ [access: "signed_in"]]]])
    end

    assert_raise ArgumentError, fn ->
      PhoenixPoppy.init(options ++ [extensions: %{"mediated-sign-in" => [@extension]}])
    end
  end

  test "validate mediated sign-in fields and scopes" do
    opts = @shop ++ [oauth: [issuer: @issuer]]
    field = %{name: "user.ID_1-pin", label: "Identificación", secret: false}

    build = fn params ->
      extension = %{@extension | fields: [Map.merge(field, params)]}
      PhoenixPoppy.init(opts ++ [extensions: %{"mediated-sign-in" => [extension]}])
    end

    assert build.(%{})

    for name <- [
          "\uFEFFclient_id",
          "id\uFEFF",
          "a+b",
          "a:b",
          "id\n",
          " first",
          "a b",
          "Ω",
          "resource"
        ] do
      assert_raise ArgumentError, fn -> build.(%{name: name}) end
    end

    assert_raise ArgumentError, fn -> build.(%{label: " "}) end
    assert_raise ArgumentError, fn -> build.(%{secret: "false"}) end

    for invalid <- [
          %{fields: []},
          %{fields: @extension.fields ++ @extension.fields},
          %{fields: [%{name: "client_id", secret: true, label: "ID"}]},
          %{scopes: ["bad scope"]}
        ] do
      assert_raise ArgumentError, fn ->
        PhoenixPoppy.init(
          @shop ++
            [
              oauth: [issuer: @issuer],
              extensions: %{"mediated-sign-in" => [Map.merge(@extension, invalid)]}
            ]
        )
      end
    end
  end

  test "encode discovery separately from protected resource metadata" do
    config =
      PhoenixPoppy.init(
        @shop ++
          [
            oauth: [
              issuer: @issuer,
              scopes_supported: ["read", "read"],
              scopes: %{"read" => "See orders"},
              scope_hints: %{"read" => [changes: "none", personal_data: true]}
            ],
            agent: [protocols: [@protocol ++ [access: "signed_in"]]],
            tasks: [endpoint: "https://shop.example/tasks"],
            web: [disabled: true],
            supported_versions: %{"1.1" => "https://shop.example/new"},
            extensions: %{
              "mediated-sign-in" => [@extension],
              "shop.example/cards" => [%{version: "1", colors: ["green"]}]
            }
          ]
      )

    doc = Jason.decode!(config.discovery["shop.example"])

    assert doc["auth"] == %{
             "issuer" => @issuer,
             "scopes" => %{"read" => "See orders"},
             "scope_hints" => %{"read" => %{"changes" => "none", "personal_data" => true}}
           }

    assert doc["tasks"] == %{"endpoint" => "https://shop.example/tasks"}
    assert doc["agent"]["protocols"] |> hd() |> Map.fetch!("access") == "signed_in"
    assert doc["extensions"]["shop.example/cards"] == [%{"version" => "1", "colors" => ["green"]}]
    assert doc["supported_versions"] == %{"1.1" => "https://shop.example/new"}
    refute Map.has_key?(doc, "oauth")

    assert Jason.decode!(config.resources["shop.example"]) == %{
             "resource" => "https://shop.example",
             "authorization_servers" => [@issuer],
             "scopes_supported" => ["read"]
           }
  end
end
