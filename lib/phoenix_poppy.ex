defmodule PhoenixPoppy do
  @moduledoc """
  Publishes Poppy 1.0 discovery from a Phoenix endpoint or Plug pipeline.

      plug PhoenixPoppy, organization: [name: "Shop", domain: "shop.example"]

  Place it before static files and the router. See [the README](README.md)
  for examples and boot-time configuration.

  ## Options

  * `:organization` requires `:name` and `:domain`; `:logo_uri` is optional.
  * `:hosts` replaces the default list containing just the organization domain.
  * `:web` defaults to guest browsing. `:apis`, `:agent`, `:tasks` and
    `:extensions` advertise services you already run.
  * `:oauth` supplies an issuer, scope descriptions, hints and supported scopes.
  * `:manage_oauth_route` defaults to true with `:oauth`, false otherwise.
    Set it to true without an issuer to return a JSON 404 before a catch-all.
  * `:protocol_version` is `"1.0"`. `:supported_versions` links other versions.
  """
  @behaviour Plug
  import Plug.Conn

  @discovery "/.well-known/poppy.json"
  @resource "/.well-known/oauth-protected-resource"
  @owned_headers ~w(cache-control cdn-cache-control netlify-cdn-cache-control vercel-cdn-cache-control cloudflare-cdn-cache-control surrogate-control vary content-type x-content-type-options etag last-modified)

  @doc "Validates the options and encodes each host's documents. Raises `ArgumentError` on invalid options."
  @impl true
  def init(options), do: PhoenixPoppy.Config.new!(options)

  @impl true
  def call(%{request_path: @discovery} = conn, config), do: serve(conn, config.discovery)

  def call(%{request_path: @resource} = conn, %{resources: resources}) when is_map(resources),
    do: serve(conn, resources)

  def call(conn, _config), do: conn

  defp serve(conn, documents) do
    case Map.get(documents, authority(conn)) do
      nil ->
        respond(conn, 404, ~s({"error":"not_found"}))

      body when conn.method in ["GET", "HEAD"] ->
        conditional_response(conn, body)

      _ ->
        conn
        |> put_resp_header("allow", "GET, HEAD")
        |> respond(405, ~s({"error":"method_not_allowed"}))
    end
  end

  defp conditional_response(conn, body) do
    # No entity tags are issued, so only the wildcard matches an existing document.
    cond do
      get_req_header(conn, "if-match") not in [[], ["*"]] ->
        respond(conn, 412, ~s({"error":"precondition_failed"}))

      get_req_header(conn, "if-none-match") == ["*"] ->
        respond(conn, 304, "")

      true ->
        respond(conn, 200, body)
    end
  end

  defp authority(conn) do
    host = String.downcase(conn.host, :ascii)
    explicit = "#{host}:#{conn.port}"

    implicit =
      if conn.port == 443 or (conn.scheme == :http and conn.port == 80), do: host, else: explicit

    # Adapters normalize malformed ports; require the raw Host to agree with the request target.
    case Enum.map(get_req_header(conn, "host"), &String.downcase(&1, :ascii)) do
      [] -> implicit
      [^explicit] when conn.port == 443 -> host
      [^explicit] -> explicit
      [^implicit] -> implicit
      _ -> nil
    end
  end

  defp respond(conn, status, body) do
    vary = get_resp_header(conn, "vary") |> Enum.flat_map(&Plug.Conn.Utils.list/1)

    vary =
      if Enum.any?(vary, &(String.downcase(&1, :ascii) in ["*", "host"])),
        do: vary,
        else: vary ++ ["Host"]

    cache = if status in [200, 304], do: "public, max-age=300", else: "no-store"

    # Plug's single-header helpers leave repeated cache directives in place.
    headers = Enum.reject(conn.resp_headers, fn {key, _} -> key in @owned_headers end)

    %{conn | resp_headers: headers}
    |> put_resp_header("cache-control", cache)
    |> put_resp_header("vary", Enum.join(vary, ", "))
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_content_type("application/json")
    |> send_resp(status, body)
    |> halt()
  end
end
