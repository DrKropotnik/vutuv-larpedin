defmodule Vutuv.CvPdf do
  @moduledoc """
  Server-side CV PDF rendering through two first-class engines (phase 5b):

    * `:latex` — Tectonic, a single binary that fetches LaTeX packages on
      demand and caches them; it also backs the `.tex` download.
    * `:typst` — nixpkgs `typst`, producing the same layout with native
      tagged-PDF bookmarks and PDF/UA-1 conformance (`--pdf-standard ua-1`;
      switch to `ua-2` once Typst releases PDF/UA-2 support).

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
          with {:ok, pdf} <- read_pdf(dir, output_name) do
            {:ok, finalize_pdf(pdf, engine)}
          end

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

  defp args(:typst, input, output, _dir),
    do: ["compile", "--pdf-standard", "ua-1", input, output]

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

  # The LaTeX engine writes `/PageMode /UseOutlines` itself (hyperref's
  # `pdfpagemode`); Typst has no language-level equivalent, so its catalog is
  # patched afterwards. Both paths fail open.
  defp finalize_pdf(pdf, :typst), do: open_outlines(pdf)
  defp finalize_pdf(pdf, _engine), do: pdf

  @doc """
  The page count of a rendered CV PDF, read from the `/Count` of the root
  `/Pages` node the document catalog points at. Backs the builder's exact
  page-fit check (the cheap, compile-free estimate lives in `VutuvWeb.CV`).
  Returns `{:ok, count}`, or `{:error, :no_page_tree}` when no page tree can
  be located.
  """
  def page_count(pdf) when is_binary(pdf) do
    with [_, pages_id] <- Regex.run(~r{/Pages\s+(\d+)\s+\d+\s+R}, pdf),
         {:ok, body} <- object_body(pdf, pages_id),
         [_, count] <- Regex.run(~r{/Count\s+(\d+)}, body) do
      {:ok, String.to_integer(count)}
    else
      _ -> {:error, :no_page_tree}
    end
  end

  # Typst cannot ask the viewer to open the PDF outline, so append an
  # incremental update that rewrites the root catalog with
  # `/PageMode /UseOutlines` — the same key the LaTeX engine sets through
  # hyperref. Every step is regex / `binary.match`-guarded (the captured
  # offsets always bound the `binary_part` ranges), so a PDF lacking the
  # expected shape falls through the `with` to its original bytes untouched —
  # the patch can never break a download.
  defp open_outlines(pdf) when is_binary(pdf) do
    with {:ok, trailer, old_startxref} <- find_trailer(pdf),
         [_, root_id, root_gen] <- Regex.run(~r{/Root\s+(\d+)\s+(\d+)\s+R}, trailer),
         {:ok, body} <- object_body(pdf, root_id),
         true <- String.contains?(body, "/Catalog"),
         catalog <- add_page_mode(String.trim(body)) do
      append_catalog_update(
        pdf,
        String.to_integer(root_id),
        String.to_integer(root_gen),
        catalog,
        trailer,
        old_startxref
      )
    else
      _ -> pdf
    end
  end

  # The text between an object's `id 0 obj` header and the next `endobj`. The
  # header must start a line, so object `1` is never found inside `11 0 obj`.
  defp object_body(pdf, id) do
    case Regex.run(~r/(?:^|\n)#{id} 0 obj\b/, pdf, return: :index) do
      [{start, len} | _] ->
        rest = binary_part(pdf, start + len, byte_size(pdf) - start - len)

        case :binary.match(rest, "endobj") do
          {e, _} -> {:ok, binary_part(rest, 0, e)}
          :nomatch -> :error
        end

      nil ->
        :error
    end
  end

  defp find_trailer(pdf) do
    case Regex.run(~r/trailer\s*(<<.*?>>)\s*startxref\s+(\d+)/s, pdf) do
      [_m, trailer, startxref] -> {:ok, trailer, String.to_integer(startxref)}
      _ -> :error
    end
  end

  defp add_page_mode(body) do
    case :binary.match(body, "<<") do
      {pos, 2} ->
        head = binary_part(body, 0, pos + 2)
        tail = binary_part(body, pos + 2, byte_size(body) - pos - 2)
        head <> "/PageMode /UseOutlines " <> tail

      :nomatch ->
        body
    end
  end

  # Mirror `Vutuv.PdfSign`'s incremental-update layout: re-emit the rewritten
  # catalog object, a one-entry xref section for it, and a trailer that chains
  # to the previous revision through `/Prev`.
  defp append_catalog_update(pdf, root_id, root_gen, catalog, trailer, old_startxref) do
    separator = if String.ends_with?(pdf, "\n"), do: "", else: "\n"
    catalog_object = "#{root_id} #{root_gen} obj\n#{catalog}\nendobj\n"
    root_offset = byte_size(pdf) + byte_size(separator)
    xref_offset = root_offset + byte_size(catalog_object)
    new_trailer = trailer_with_prev(trailer, old_startxref)

    xref =
      "xref\n#{root_id} 1\n#{xref_entry(root_offset, root_gen)}trailer\n#{new_trailer}\n"

    pdf <>
      separator <>
      catalog_object <>
      xref <>
      "startxref\n#{xref_offset}\n%%EOF\n"
  end

  defp trailer_with_prev(trailer, old_startxref) do
    binary_part(trailer, 0, byte_size(trailer) - 2) <> " /Prev #{old_startxref} >>"
  end

  defp xref_entry(offset, gen) do
    off = offset |> Integer.to_string() |> String.pad_leading(10, "0")
    g = gen |> Integer.to_string() |> String.pad_leading(5, "0")
    "#{off} #{g} n \n"
  end
end
