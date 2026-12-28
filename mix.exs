defmodule Qpax.MixProject do
  use Mix.Project

  @version "0.1.1"
  @source_url "https://github.com/c2bw/qpax"

  def project do
    [
      app: :qpax,
      version: @version,
      elixir: "~> 1.16",
      description:
        "QPACK field compression for HTTP/3 with connection-local encoder and decoder state",
      source_url: @source_url,
      deps: docs_deps(),
      docs: [
        main: "readme",
        source_ref: "v#{@version}",
        extras: ["README.md", "GUIDE.md", "MATRIX.md", "CHANGELOG.md"],
        formatters: ["html"]
      ],
      package: [
        name: "qpax",
        licenses: ["MIT"],
        links: %{
          "GitHub" => @source_url,
          "RFC 9204" => "https://www.rfc-editor.org/rfc/rfc9204.html",
          "Documentation" => "https://hexdocs.pm/qpax/"
        },
        files: ~w(lib examples mix.exs README.md GUIDE.md CHANGELOG.md LICENSE NOTICE MATRIX.md)
      ]
    ]
  end

  # ExDoc exists only in the docs environment, and hex.publish builds the docs.
  def cli, do: [preferred_envs: [docs: :docs, "hex.publish": :docs]]

  # Keep a clean test checkout usable even without the Hex archive.
  defp docs_deps do
    if Mix.env() == :docs, do: [{:ex_doc, "~> 0.40.0", only: :docs, runtime: false}], else: []
  end
end
