defmodule Vutuv.CvPdf do
  @moduledoc """
  Server-side CV PDF rendering through two first-class engines (phase 5b):

    * `:latex` — Tectonic, a single binary that fetches LaTeX packages on
      demand and caches them; it also backs the `.tex` download.
    * `:typst` — nixpkgs `typst`, producing the same layout with native
      tagged-PDF bookmarks.

  Neither engine is "preferred": members choose the engine in the CV builder
  and keep a persisted default preference (`:cv_pdf_engine`).  Capability
  detection follows `Vutuv.QualificationDocument.pdf_supported?/0` — probe for
  each binary once and cache the verdict in `:persistent_term` for the VM's
  lifetime. Installs without that engine simply do not offer it (the controller
  answers 404 — the same shape as the PDF-document fallback). The legacy
  `{__MODULE__, :supported}` key stays honoured as a global test/operator
  switch, so an explicit `false` disables every engine.

  Compilation runs in a task with a hard timeout and a temporary output
  directory; Tectonic is invoked with `--untrusted` so the document cannot
  write outside the outdir, and the produced PDF is size-capped before it
  reaches the caller.
  """

  @engines %{latex: "tectonic", typst: "typst"}
  @timeout_ms 120_000
  @max_pdf_bytes 50 * 1024 * 1024

  @doc "The supported engine identifiers, in display order."
  def engines, do: [:latex, :typst]

  @doc """
  Whether this host can render CV PDFs at all (either engine binary on
  `$PATH`). Probed once per engine, cached for the VM's lifetime;
  `reset_cache/0` re-probes (used by tests and after an operator installs a
  binary).
  """
  def supported?, do: Enum.any?(engines(), &supported?/1)

  @doc """
  Whether `engine` (`:latex` or `:typst`, or its string name) is available.
  """
  def supported?(engine) do
    case normalize_engine(engine) do
      nil ->
        false

      engine ->
        case :persistent_term.get({__MODULE__, :supported}, :unknown) do
          false -> false
          _ -> probe(engine)
        end
    end
  end

  @doc "The engines whose binaries are available on this host, in display order."
  def supported_engines, do: Enum.filter(engines(), &supported?/1)

  defp probe(engine) do
    key = {__MODULE__, :supported, engine}

    case :persistent_term.get(key, :unknown) do
      :unknown ->
        supported = System.find_executable(Map.fetch!(@engines, engine)) != nil
        :persistent_term.put(key, supported)
        supported

      verdict ->
        verdict
    end
  end

  @doc "Test/operator seam: forget every cached capability verdict."
  def reset_cache do
    :persistent_term.erase({__MODULE__, :supported})
    Enum.each(engines(), &:persistent_term.erase({__MODULE__, :supported, &1}))
  end

  @doc """
  Compile `source` to PDF bytes with `engine` (defaults to `:latex`). Returns
  `{:ok, binary}` on success, or `{:error, reason}` (`:unsupported`, `:timeout`,
  `:too_large`, `{:compile, code, output}`) so the controller can answer a
  clean error.
  """
  def render(source, engine \\ :latex)

  def render(source, engine) when is_binary(source) do
    case normalize_engine(engine) do
      nil ->
        {:error, :unsupported}

      engine ->
        if supported?(engine), do: do_render(source, engine), else: {:error, :unsupported}
    end
  end

  defp do_render(source, engine) do
    dir = System.tmp_dir!() |> Path.join("vutuv-cv-pdf-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    try do
      {input_name, output_name} = filenames(engine)
      File.write!(Path.join(dir, input_name), source)

      task =
        Task.async(fn ->
          System.cmd(binary(engine), args(engine, input_name, output_name, dir),
            cd: dir,
            stderr_to_stdout: true
          )
        end)

      case Task.yield(task, @timeout_ms) || Task.shutdown(task, :brutal_kill) do
        {:ok, {_output, 0}} ->
          read_pdf(dir, output_name)

        {:ok, {output, code}} ->
          {:error, {:compile, code, String.slice(output, 0, 4_000)}}

        nil ->
          {:error, :timeout}
      end
    after
      File.rm_rf(dir)
    end
  end

  defp binary(:latex), do: Map.fetch!(@engines, :latex)
  defp binary(:typst), do: Map.fetch!(@engines, :typst)

  defp filenames(:latex), do: {"cv.tex", "cv.pdf"}
  defp filenames(:typst), do: {"cv.typ", "cv.pdf"}

  defp args(:latex, input, _output, dir), do: ["--untrusted", "--outdir", dir, input]
  defp args(:typst, input, output, _dir), do: ["compile", input, output]

  defp normalize_engine(engine) when engine in [:latex, :typst], do: engine
  defp normalize_engine("latex"), do: :latex
  defp normalize_engine("typst"), do: :typst
  defp normalize_engine(_engine), do: nil

  defp read_pdf(dir, name) do
    path = Path.join(dir, name)

    with true <- File.exists?(path),
         {:ok, %File.Stat{size: size}} when size <= @max_pdf_bytes <- File.stat(path),
         {:ok, pdf} <- File.read(path) do
      {:ok, pdf}
    else
      _ -> {:error, :no_pdf}
    end
  end
end
