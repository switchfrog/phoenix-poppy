# PhoenixPoppy

Serve [Poppy 1.0](https://personalagentprotocol.org/docs/1.0/spec.md) discovery from a Phoenix endpoint or a plain [Plug](https://hexdocs.pm/plug) pipeline. Phoenix itself isn't a runtime dependency.

Add `{:phoenix_poppy, "~> 0.1.0"}` to `deps` in `mix.exs`, run `mix deps.get`, and put the plug in `lib/my_app_web/endpoint.ex` before `Plug.Static` and your router:

```elixir
defmodule MyAppWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :my_app

  plug PhoenixPoppy,
    organization: [name: "Paper Shop", domain: "paper.example"],
    # Omit if another plug or route already serves /.well-known/oauth-protected-resource
    manage_oauth_route: true

  plug Plug.Static, at: "/", from: :my_app, gzip: false
  # ...
  plug MyAppWeb.Router
end
```

`domain` is your public hostname, not a URL. The plug only answers for configured hosts, so pass `Host` when testing locally against `mix phx.server`:

```sh
curl -i -H "Host: paper.example" http://localhost:4000/.well-known/poppy.json
```

```json
{
  "protocol_version": "1.0",
  "organization": {"name": "Paper Shop", "domain": "paper.example"},
  "web": {}
}
```

`"web": {}` tells personal agents they can browse as guests. PhoenixPoppy only serves the discovery JSON; it doesn't detect agents, authenticate requests, or implement the endpoints you advertise.

Without `:oauth`, the plug leaves `/.well-known/oauth-protected-resource` to your app unless `manage_oauth_route: true` is set, which returns a JSON `404` (`{"error":"not_found"}`) before a catch-all route can render your homepage with `200`. Run [`poppy-conformance`](https://github.com/switchfrog/poppy-conformance) (Node.js 22.18+) to verify both routes and host isolation:

```sh
npx poppy-conformance --url http://127.0.0.1:4000 --host paper.example
```

## OAuth

If another plug, router, or controller already serves `/.well-known/oauth-protected-resource`, add `manage_oauth_route: false` alongside `oauth` so PhoenixPoppy doesn't intercept it. Make sure your response sets `resource` to `"https://<host>"` and lists the issuer in `authorization_servers`.

```elixir
defmodule MyAppWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :my_app

  plug PhoenixPoppy,
    organization: [name: "Paper Shop", domain: "paper.example"],
    oauth: [
      issuer: "https://accounts.paper.example",
      scopes_supported: ["orders:read"],
      scopes: %{"orders:read" => "Look up your orders and delivery dates"},
      scope_hints: %{"orders:read" => %{changes: "none", personal_data: true}}
    ]

  # ...
  plug MyAppWeb.Router
end
```

Setting `:oauth` adds `auth` to `poppy.json` and claims `/.well-known/oauth-protected-resource` for [RFC 9728](https://www.rfc-editor.org/rfc/rfc9728) metadata, including JSON 404s on unlisted hosts. `scopes` and `scope_hints` go under `auth`; `scopes_supported` goes into the resource metadata and is omitted when empty. Your authorization server's metadata must list each origin (for example `https://paper.example`, with no trailing slash) in `protected_resources`.

To keep the issuer on record while turning off sign-in for personal agents, set `disabled: true` inside `oauth`.

## Options

Only advertise endpoints you actually run. For an MCP-only service on a plain `Plug.Builder` pipeline with web browsing turned off:

```elixir
defmodule MyApp.Pipeline do
  use Plug.Builder

  plug PhoenixPoppy,
    organization: [name: "Paper Shop", domain: "paper.example"],
    web: [disabled: true],
    apis: [[type: "mcp", url: "https://paper.example/mcp", description: "Search stationery"]]
end
```

Nested objects accept keyword lists or plain maps (use `%{}` for an empty object since `[]` is a list, and don't mix atom and string forms of the same key). Protocol values like `"mcp"`, `"signed_in"`, and `"reversible"` must be strings. Every advertised URL must use `https://` on a dotted host without credentials, fragments, or an explicit `:443` port.

| Option | Purpose |
| --- | --- |
| `organization` | Required `name` and `domain` (dotted host with optional non-default port; omit `:443`), plus optional `logo_uri`. |
| `web` | Defaults to `%{}` (guest browsing). Accepts `browser_session_endpoint` (no query string), `unscoped: true` (full account access on join; requires `browser_session_endpoint`), or `disabled: true` (requires `apis` or `agent`). |
| `oauth` | `issuer` (no query string), plus optional `disabled`, `scopes_supported`, `scopes`, and `scope_hints` (`changes`: `"none"`, `"reversible"`, or `"irreversible"`; `personal_data`: boolean). |
| `manage_oauth_route` | Boolean. Defaults to `true` with `oauth` and `false` without it. |
| `apis` | List of `[type: ..., url: ..., description: ...]` entries where `type` is `"openapi"` or `"mcp"`. |
| `agent` | `[protocols: [...]]`, each with `type`, `endpoint`, and `description`. A `"poppy"` protocol may set `access` to `"session"` or `"signed_in"` (requires an enabled issuer). UCP Ask needs the `ucp` extension and a single host with `endpoint` at `https://<host>/.well-known/ucp` (no query string). |
| `tasks` | `[endpoint: "https://paper.example/tasks"]`. |
| `extensions` | Nonempty version lists (`[%{version: "1", ...}]`) keyed by standard name (`"browser-control"`, `"disclosures"`, `"links"`, `"mediated-sign-in"`, `"operations"`, `"ucp"`) or `"<domain>/<name>"`. `"browser-control"` and `"operations"` (with an `endpoint`) require `browser_session_endpoint`; `"mediated-sign-in"` requires an enabled issuer (v1 requires `scopes` and `fields`). |
| `supported_versions` | Map of other `"major.minor"` versions to HTTPS URLs at another path on the same host (single-host configs only). |
| `hosts` | Nonempty list of authorities replacing `[organization.domain]`, e.g. `["paper.example", "www.paper.example"]` (omit `:443`). Each host gets its own `organization.domain` and OAuth `resource`. |

## Reading the domain at boot

Phoenix normally initializes endpoint plugs at compile time in production. Calling `System.fetch_env!/1` in the plug options reads the build machine's environment. Switching `:plug_init_mode` to `:runtime` doesn't defer those options. It runs `init/1` on every request, even for `/health`.

To validate options and pre-encode the documents once when a release boots, build the config in `config/runtime.exs`:

```elixir
import Config

config :my_app, :poppy,
  PhoenixPoppy.init(organization: [name: "Paper Shop", domain: System.fetch_env!("POPPY_HOST")])
```

Replace the module plug in `MyAppWeb.Endpoint` with a function plug:

```elixir
defmodule MyAppWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :my_app

  plug :poppy
  # ...
  plug MyAppWeb.Router

  defp poppy(conn, _opts) do
    PhoenixPoppy.call(conn, Application.fetch_env!(:my_app, :poppy))
  end
end
```

Invalid configuration raises `ArgumentError` during startup before the first request.

## Pipeline, proxies, and caching

Place `PhoenixPoppy` after HTTPS enforcement (`Plug.SSL`) and any CORS plug, and before `Plug.Static`, `Plug.Session`, and your router. That keeps upstream CORS headers intact and avoids setting session cookies on public responses.

Only the exact paths match. Published documents support `GET` and `HEAD` and are publicly cacheable for five minutes (`Vary: Host`). Other methods get a `405` with `Allow: GET, HEAD`; unlisted hosts get a JSON `404` with `Cache-Control: no-store`. Your HTTP server may reject malformed requests or normalize HTTP/2 authorities before Plug runs.

Keep the public `Host` intact at your proxy. When a `Host` header is present, any mismatch with `conn.host` or `conn.port` returns 404. Over HTTP/2, clients often send only `:authority` with no `Host` header, leaving the plug to trust `conn.host` and `conn.port` from the adapter (including changes made by earlier plugs). For TLS termination behind a trusted proxy, `rewrite_on: [:x_forwarded_proto]` is safe; don't enable `:x_forwarded_host` or `:x_forwarded_port` unless your edge strips or overwrites those headers.

Key proxy and CDN caches by host and port. With a CORS origin allowlist, also key by `Origin` or set `Vary: Origin` on every response, even when the request has no `Origin` header. Purge cached documents after config changes.

To serve one config across multiple domains, pass `hosts`. For separate brands on one endpoint, branch by host before calling `PhoenixPoppy`; don't chain instances, because the first will halt with a 404 on the second's domain.

## Development

Requires Elixir 1.16+, Plug 1.16+, and Jason 1.4+. Clone [poppy-conformance](https://github.com/switchfrog/poppy-conformance) alongside this directory (or set `POPPY_VECTORS` to its `vectors/config-vectors.json`), then run `mix deps.get && mix test`.

[MIT](LICENSE)
