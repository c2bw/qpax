defmodule Qpax.MixProject do
  use Mix.Project

  def project do
    [
      app: :qpax,
      version: "0.1.0",
      elixir: "~> 1.16",
      description:
        "QPACK field compression for HTTP/3 with connection-local encoder and decoder state",
      deps: docs_deps(),
      docs: [
        main: "readme",
        extras: ["README.md", "GUIDE.md", "MATRIX.md", "CHANGELOG.md"],
        formatters: ["html"]
      ],
      package: [
        name: "qpax",
        licenses: ["MIT"],
        links: %{
          "RFC 9204" => "https://www.rfc-editor.org/rfc/rfc9204.html",
          "Documentation" => "https://hexdocs.pm/qpax/"
        },
        files: ~w(lib examples mix.exs README.md GUIDE.md CHANGELOG.md LICENSE NOTICE MATRIX.md)
      ]
    ]
  end

  def cli, do: [preferred_envs: [docs: :docs]]

  # Keep a clean test checkout usable even without the Hex archive.
  defp docs_deps do
    if Mix.env() == :docs, do: [{:ex_doc, "~> 0.40.0", only: :docs, runtime: false}], else: []
  end
end
