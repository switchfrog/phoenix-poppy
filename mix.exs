defmodule PhoenixPoppy.MixProject do
  use Mix.Project

  @source "https://github.com/switchfrog/phoenix-poppy"
  @version "0.1.0"

  def application do
    [extra_applications: if(Mix.env() == :test, do: [:inets], else: [])]
  end

  def project do
    [
      app: :phoenix_poppy,
      version: @version,
      elixir: "~> 1.16",
      description:
        "Serve Personal Agent Protocol (Poppy 1.0) discovery and RFC 9728 OAuth metadata with Phoenix or Plug.",
      source_url: @source,
      docs: [main: "readme", extras: ["README.md", "LICENSE"], source_ref: "v" <> @version],
      package: [
        files: ~w(lib .formatter.exs mix.exs README.md LICENSE),
        licenses: ["MIT"],
        links: %{
          "GitHub" => @source,
          "Issues" => @source <> "/issues",
          "Documentation" => "https://hexdocs.pm/phoenix_poppy",
          "Poppy specification" => "https://personalagentprotocol.org/docs/1.0/spec.md",
          "RFC 9728" => "https://www.rfc-editor.org/rfc/rfc9728"
        }
      ],
      deps: [
        {:plug, "~> 1.16"},
        {:jason, "~> 1.4"},
        {:bandit, "~> 1.6", only: :test},
        {:phoenix, "~> 1.7", only: :test},
        {:ex_doc, "~> 0.34", only: :dev, runtime: false}
      ]
    ]
  end
end
