defmodule PhoenixPoppy.Authority do
  @moduledoc false

  @label ~r/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/

  def parse!(value, field) do
    with true <- is_binary(value),
         authority = String.downcase(value, :ascii),
         [name | port] <- :binary.split(authority, ":"),
         true <- byte_size(name) <= 253 and valid_port?(port),
         [_, _ | _] = labels <- String.split(name, "."),
         true <- Enum.all?(labels, &Regex.match?(@label, &1)),
         true <- valid_address?(name) do
      authority
    else
      _ ->
        raise ArgumentError, "#{field}: expected a dotted host with an optional non-default port"
    end
  end

  defp valid_port?([]), do: true

  defp valid_port?([port]) do
    # String.to_integer/1 also accepts signs and leading zeroes.
    port != "443" and Regex.match?(~r/\A[1-9][0-9]{0,4}\z/, port) and
      String.to_integer(port) <= 65_535
  end

  defp valid_address?(name) do
    # URL clients treat numeric suffixes as IPv4, including hex, octal and abbreviated forms.
    if Regex.match?(~r/\.(?:[0-9]+|0x[0-9a-f]*)\z/, name) do
      case :inet.parse_ipv4strict_address(String.to_charlist(name)) do
        {:ok, ip} -> ip != {0, 0, 0, 0}
        _ -> false
      end
    else
      true
    end
  end

  def https!(value, field, kind \\ :url) do
    # URI.new/1 loses empty and zero-padded ports, explicit :443 and accepts stray percent signs.
    with "https://" <> rest <- value,
         false <- Regex.match?(~r/%(?![0-9a-fA-F]{2})/, value),
         {:ok, %URI{fragment: nil, query: query} = uri} <- URI.new(value),
         true <- kind != :base or is_nil(query) do
      [raw | _] = :binary.split(rest, ["/", "?"])
      %{uri | authority: parse!(raw, field)}
    else
      _ ->
        forbidden =
          if kind == :base, do: "credentials, query or fragment", else: "credentials or fragment"

        raise ArgumentError, "#{field}: expected an HTTPS URL without #{forbidden}"
    end
  end
end
