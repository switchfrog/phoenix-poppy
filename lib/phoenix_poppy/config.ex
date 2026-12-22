defmodule PhoenixPoppy.Config do
  @moduledoc false
  alias PhoenixPoppy.Authority

  @enforce_keys [:discovery, :resources]
  defstruct @enforce_keys
  @type documents :: %{String.t() => binary()}
  @type t :: %__MODULE__{discovery: documents(), resources: documents() | nil}

  @options ~w(organization protocol_version supported_versions web apis agent tasks extensions oauth hosts manage_oauth_route)
  @standard ~w(browser-control disclosures links mediated-sign-in operations ucp)
  @reserved ~w(grant_type scope client_id client_secret client_assertion client_assertion_type resource sign_in_id one_time_code)

  @spec new!(keyword() | map()) :: t()
  def new!(options) do
    config = options |> normalize() |> object!("options", @options)
    organization = object!(config["organization"], "organization", ~w(name domain logo_uri))
    text!(organization["name"], "organization.name")

    if Map.has_key?(organization, "logo_uri"),
      do: Authority.https!(organization["logo_uri"], "organization.logo_uri")

    domain = Authority.parse!(organization["domain"], "organization.domain")

    hosts =
      case Map.fetch(config, "hosts") do
        :error ->
          [domain]

        {:ok, list} ->
          list |> nonempty!("hosts") |> Enum.map(&Authority.parse!(&1, "hosts")) |> Enum.uniq()
      end

    oauth = if Map.has_key?(config, "oauth"), do: oauth!(config["oauth"])

    manage =
      boolean!(Map.get(config, "manage_oauth_route", not is_nil(oauth)), "manage_oauth_route")

    document = discovery!(config, hosts, oauth)

    discovery =
      Map.new(hosts, fn host ->
        {host, Jason.encode!(put_in(document, ["organization", "domain"], host))}
      end)

    %__MODULE__{discovery: discovery, resources: resources(manage, oauth, hosts)}
  end

  defp resources(false, _, _), do: nil
  defp resources(true, nil, _), do: %{}

  defp resources(true, oauth, hosts) do
    metadata = %{"authorization_servers" => [oauth["issuer"]]}
    scopes = Enum.uniq(Map.get(oauth, "scopes_supported", []))
    metadata = if scopes == [], do: metadata, else: Map.put(metadata, "scopes_supported", scopes)

    Map.new(hosts, fn host ->
      {host, Jason.encode!(Map.put(metadata, "resource", "https://" <> host))}
    end)
  end

  defp discovery!(config, hosts, oauth) do
    unless Map.get(config, "protocol_version", "1.0") == "1.0",
      do: invalid!("protocol_version", "expected 1.0")

    for {version, url} <-
          object!(Map.get(config, "supported_versions", %{}), "supported_versions") do
      uri = Authority.https!(url, "supported_versions")
      # Clients resolve dot segments before sending the request, even if a query is present.
      normalized = :uri_string.normalize(%{path: uri.path || ""}, [:return_map])

      unless version != "1.0" and Regex.match?(~r/\A[0-9]+\.[0-9]+\z/, version) and
               hosts == [uri.authority] and normalized.path != "/.well-known/poppy.json" do
        invalid!(
          "supported_versions",
          "expected another major.minor version at a different path on the serving host"
        )
      end
    end

    sign_in = not is_nil(oauth) and oauth["disabled"] != true
    web = web!(Map.get(config, "web", %{}))
    apis = Map.get(config, "apis", [])
    unless is_list(apis), do: invalid!("apis", "expected a list")
    Enum.each(apis, &api!/1)

    if web["disabled"] == true and apis == [] and not Map.has_key?(config, "agent"),
      do: invalid!("web.disabled", "requires an API or agent")

    if Map.has_key?(config, "tasks") do
      tasks = object!(config["tasks"], "tasks", ~w(endpoint))
      Authority.https!(tasks["endpoint"], "tasks.endpoint")
    end

    extensions = Map.get(config, "extensions", %{})
    extensions!(extensions, sign_in, Map.has_key?(web, "browser_session_endpoint"))

    if Map.has_key?(config, "agent"),
      do: agent!(config["agent"], sign_in, hosts, extensions)

    doc =
      config
      |> Map.take(~w(organization supported_versions apis agent tasks extensions))
      |> Map.merge(%{"web" => web, "protocol_version" => "1.0"})

    if oauth, do: Map.put(doc, "auth", Map.delete(oauth, "scopes_supported")), else: doc
  end

  defp web!(value) do
    web = object!(value, "web", ~w(disabled unscoped browser_session_endpoint))
    join = Map.has_key?(web, "browser_session_endpoint")

    if join,
      do: Authority.https!(web["browser_session_endpoint"], "web.browser_session_endpoint", :base)

    if boolean!(Map.get(web, "disabled", false), "web.disabled") and join,
      do: invalid!("web.disabled", "cannot offer browser join")

    if boolean!(Map.get(web, "unscoped", false), "web.unscoped") and not join,
      do: invalid!("web.unscoped", "requires browser_session_endpoint")

    web
  end

  defp api!(value) do
    api = object!(value, "apis", ~w(type url description))
    unless api["type"] in ~w(openapi mcp), do: invalid!("apis.type", "expected openapi or mcp")
    Authority.https!(api["url"], "apis.url")
    text!(api["description"], "apis.description")
  end

  defp oauth!(value) do
    oauth = object!(value, "oauth", ~w(issuer disabled scopes scopes_supported scope_hints))
    Authority.https!(oauth["issuer"], "oauth.issuer", :base)
    boolean!(Map.get(oauth, "disabled", false), "oauth.disabled")
    supported = Map.get(oauth, "scopes_supported", [])
    unless is_list(supported), do: invalid!("oauth.scopes_supported", "expected a list")
    Enum.each(supported, &scope!/1)

    for {name, description} <- object!(Map.get(oauth, "scopes", %{}), "oauth.scopes") do
      scope!(name)
      text!(description, "oauth.scopes")
    end

    for {name, hint} <- object!(Map.get(oauth, "scope_hints", %{}), "oauth.scope_hints") do
      scope!(name)
      object!(hint, "oauth.scope_hints", ~w(changes personal_data))
      boolean!(hint["personal_data"], "oauth.scope_hints.personal_data")

      unless hint["changes"] in ~w(none reversible irreversible),
        do: invalid!("oauth.scope_hints.changes", "expected none, reversible or irreversible")
    end

    oauth
  end

  defp agent!(value, sign_in, hosts, extensions) do
    agent = object!(value, "agent", ~w(protocols))

    for protocol <- nonempty!(agent["protocols"], "agent.protocols") do
      object!(protocol, "agent.protocols", ~w(type endpoint description access))
      text!(protocol["type"], "agent.protocols.type")
      text!(protocol["description"], "agent.protocols.description")

      if protocol["type"] == "ucp" do
        uri = Authority.https!(protocol["endpoint"], "agent.protocols.endpoint", :base)

        unless Map.has_key?(extensions, "ucp") and hosts == [uri.authority] and
                 uri.path == "/.well-known/ucp" do
          invalid!(
            "agent.protocols.endpoint",
            "UCP Ask requires extensions.ucp and the serving host's /.well-known/ucp profile"
          )
        end
      else
        Authority.https!(protocol["endpoint"], "agent.protocols.endpoint")
      end

      if Map.has_key?(protocol, "access") do
        unless protocol["type"] == "poppy" and protocol["access"] in ~w(session signed_in),
          do:
            invalid!(
              "agent.protocols.access",
              "expected session or signed_in on a poppy protocol"
            )

        if protocol["access"] == "signed_in" and not sign_in,
          do: invalid!("agent.protocols.access", "requires an enabled issuer")
      end
    end
  end

  defp extensions!(extensions, sign_in, join) do
    for {name, entries} <- object!(extensions, "extensions") do
      pattern = version_pattern!(name)

      for entry <- nonempty!(entries, "extensions") do
        object!(entry, "extensions")
        version = entry["version"]

        unless is_binary(version) and Regex.match?(pattern, version) do
          invalid!("extensions.version", "expected a major version or printable custom version")
        end

        endpoint = Map.has_key?(entry, "endpoint")
        if endpoint, do: Authority.https!(entry["endpoint"], "extensions.endpoint")

        if not join and (name == "browser-control" or (name == "operations" and endpoint)),
          do: invalid!("extensions", "browser access requires browser_session_endpoint")

        if name == "mediated-sign-in" do
          unless sign_in, do: invalid!("mediated-sign-in", "requires an enabled issuer")
          if version == "1", do: mediated!(entry)
        end
      end
    end
  end

  defp version_pattern!(name) when name in @standard, do: ~r/\A[1-9][0-9]*\z/

  defp version_pattern!(name) do
    case Regex.run(~r/\A([^\/:]+)\/[!-~]+\z/, name) do
      [_, domain] -> Authority.parse!(domain, "extensions")
      _ -> invalid!("extensions", "expected domain/name")
    end

    ~r/\A(?!0[0-9]+\z)[!-~](?:[ -~]*[!-~])?\z/
  end

  defp mediated!(entry) do
    Enum.each(nonempty!(entry["scopes"], "mediated-sign-in.scopes"), &scope!/1)

    names =
      for field <- nonempty!(entry["fields"], "mediated-sign-in.fields") do
        object!(field, "mediated-sign-in.fields", ~w(name label secret))
        name = text!(field["name"], "mediated-sign-in.fields.name")

        # String.trim/1 leaves BOMs intact; token parameters use RFC 6749 §8.2's ASCII grammar.
        if name in @reserved or not Regex.match?(~r/\A[A-Za-z0-9._-]+\z/, name),
          do: invalid!("mediated-sign-in", "reserved or invalid field name")

        text!(field["label"], "mediated-sign-in.fields.label")
        boolean!(field["secret"], "mediated-sign-in.fields.secret")
        name
      end

    if Enum.uniq(names) != names, do: invalid!("mediated-sign-in", "duplicate field name")
  end

  defp normalize(value) when is_list(value) do
    if List.improper?(value), do: invalid!("options", "expected a proper list")
    # Keyword.keyword?([]) is true, but an empty JSON array must stay an array.
    if value != [] and Keyword.keyword?(value),
      do: normalize_object(value),
      else: Enum.map(value, &normalize/1)
  end

  defp normalize(value) when is_map(value) and not is_struct(value), do: normalize_object(value)
  defp normalize(value) when is_boolean(value) or is_number(value) or is_nil(value), do: value

  defp normalize(value) when is_binary(value) do
    unless String.valid?(value), do: invalid!("options", "invalid UTF-8")
    value
  end

  defp normalize(_) do
    invalid!(
      "options",
      "expected JSON values, maps or keyword lists; use strings for atom values"
    )
  end

  defp normalize_object(value) do
    Enum.reduce(value, %{}, fn {key, child}, map ->
      key = if is_atom(key) and key not in [nil, true, false], do: Atom.to_string(key), else: key

      unless is_binary(key) and String.valid?(key), do: invalid!("options", "invalid key")
      if Map.has_key?(map, key), do: invalid!("options", "duplicate key #{inspect(key)}")

      Map.put(map, key, normalize(child))
    end)
  end

  defp object!(value, field, keys \\ nil) do
    unless is_map(value),
      do: invalid!(field, "expected a map or nonempty keyword list; use %{} for an empty object")

    if key = keys && Enum.find(Map.keys(value), &(&1 not in keys)) do
      invalid!(
        field,
        "unexpected option #{inspect(key)}; expected one of #{Enum.join(keys, ", ")}"
      )
    end

    value
  end

  defp nonempty!([_ | _] = list, _field), do: list
  defp nonempty!(_, field), do: invalid!(field, "expected a nonempty list")
  defp boolean!(value, _) when is_boolean(value), do: value
  defp boolean!(_, field), do: invalid!(field, "expected a boolean")

  defp text!(value, field) do
    # String.trim/1 does not treat a BOM as whitespace, unlike JSON consumers in JavaScript.
    unless is_binary(value) and Regex.match?(~r/[^\s\x{FEFF}]/u, value),
      do: invalid!(field, "expected nonblank text")

    value
  end

  defp scope!(value) do
    unless is_binary(value) and Regex.match?(~r/\A[\x21\x23-\x5B\x5D-\x7E]+\z/, value),
      do: invalid!("scope", "expected an OAuth scope token")
  end

  defp invalid!(field, reason), do: raise(ArgumentError, "#{field}: #{reason}")
end
