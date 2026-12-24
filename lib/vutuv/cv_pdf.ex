defmodule Vutuv.CvPdf do
  @moduledoc """
  Server-side CV PDF rendering through Tectonic (phase 5b) — the decided
  engine: a single binary that fetches LaTeX packages on demand and caches
  them, no browser and no texlive proper.

  Capability detection follows `Vutuv.QualificationDocument.pdf_supported?/0`
  exactly: probe for the `tectonic` binary once, cache the verdict in
  `:persistent_term` for the VM's lifetime. Installs without it simply do not
  offer the `.tex → .pdf` download (the builder hides the option and the
  controller answers 404 — the same shape as the PDF-document fallback).

  Compilation runs in a task with a hard timeout and a temporary output
  directory; Tectonic is invoked with `--untrusted` so the document cannot
  write outside the outdir, and the produced PDF is size-capped before it
  reaches the caller.
  """

  @binary "tectonic"
  @timeout_ms 120_000
  @max_pdf_bytes 50 * 1024 * 1024

  @doc """
  Whether this host can render CV PDFs (the `tectonic` binary on `$PATH`).
  Probed once, cached for the VM's lifetime; `reset_cache/0` re-probes (used
  by tests and after an operator installs the binary).
  """
  def supported? do
    case :persistent_term.get({__MODULE__, :supported}, :unknown) do
      :unknown ->
        supported = System.find_executable(@binary) != nil
        :persistent_term.put({__MODULE__, :supported}, supported)
        supported

      verdict ->
        verdict
    end
  end

  @doc "Test/operator seam: forget the cached capability verdict."
  def reset_cache, do: :persistent_term.erase({__MODULE__, :supported})

  @doc """
  Compile `tex` to PDF bytes. Returns `{:ok, binary}` on success, or
  `{:error, reason}` (`:unsupported`, `:timeout`, `:too_large`,
  `{:compile, output}`) so the controller can answer a clean error.
  """
  def render(tex) when is_binary(tex) do
    if supported?() do
      do_render(tex)
    else
      {:error, :unsupported}
    end
  end

  defp do_render(tex) do
    dir = System.tmp_dir!() |> Path.join("vutuv-cv-pdf-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    try do
      input = Path.join(dir, "cv.tex")
      File.write!(input, tex)

      task =
        Task.async(fn ->
          System.cmd(@binary, ["--untrusted", "--outdir", dir, "cv.tex"],
            cd: dir,
            stderr_to_stdout: true
          )
        end)

      case Task.yield(task, @timeout_ms) || Task.shutdown(task, :brutal_kill) do
        {:ok, {_output, 0}} ->
          read_pdf(dir)

        {:ok, {output, code}} ->
          {:error, {:compile, code, String.slice(output, 0, 4_000)}}

        nil ->
          {:error, :timeout}
      end
    after
      File.rm_rf(dir)
    end
  end

  defp read_pdf(dir) do
    path = Path.join(dir, "cv.pdf")

    with true <- File.exists?(path),
         {:ok, %File.Stat{size: size}} when size <= @max_pdf_bytes <- File.stat(path),
         {:ok, pdf} <- File.read(path) do
      {:ok, pdf}
    else
      _ -> {:error, :no_pdf}
    end
  end
end
