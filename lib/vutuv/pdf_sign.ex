defmodule Vutuv.PdfSign do
  @moduledoc """
  Site-level cryptographic signing for the CV PDF export.

  The member's CV is rendered by `Vutuv.CvPdf` to plain PDF bytes, then
  `maybe_sign/2` appends a detached CMS (PKCS#7) signature through the
  official OpenSSL CLI (`openssl cms -sign`) with a self-signed X.509
  certificate generated once per installation by
  `scripts/pdf_signing/generate_cert.sh`. The signature is an incremental
  PDF update: a new revision of the Catalog gains an `/AcroForm` with an
  invisible `/FT /Sig` field, and its `/V` signature dictionary carries the
  `/ByteRange` and the RSA signature in `/Contents`. The signer certificate
  travels inside the CMS, so the signed PDF is self-contained; there is no
  member-specific key material on the server.

  OpenSSL is invoked as an external binary because OTP's `:public_key` ships
  the CMS ASN.1 modules but no high-level CMS SignedData signer. The signed
  bytes are independent of the PDF's content length (detached signature), so
  the signature length depends only on the certificate and key; the
  placeholder is sized by signing a dummy first, and signing the real byte
  range then yields exactly the same DER length.

  `maybe_sign/2` is the entry point used by the CV download: it is gated by
  the `pdf_signing` installation flag, the configured key/cert pair and an
  `openssl` on `$PATH`, and it **fails open** (returns the original PDF and
  logs a warning) so a missing tool or certificate never turns a CV download
  into a 500. `?sign=0` on the export URL opts out for one download.
  """

  require Logger

  alias Vutuv.Settings

  @timeout_ms 30_000
  @max_pdf_bytes 50 * 1024 * 1024
  @probe_content "vutuv-pdf-signing-length-probe"
  @byte_range_placeholder "[0 0000000000 0000000000 0000000000]"

  @doc """
  Whether this host can sign CV PDFs right now: the installation flag is on,
  the configured certificate and key exist, and the `openssl` binary was
  found. `reset_cache/0` re-probes the binary (used by tests and operators
  after installing or moving the tool).
  """
  def available? do
    Settings.pdf_signing?() and
      match?({:ok, _}, openssl_binary()) and
      match?({:ok, _}, configured_path([], :key_path, :key)) and
      match?({:ok, _}, configured_path([], :cert_path, :cert))
  end

  @doc "Test/operator seam: forget the cached `openssl` capability probe."
  def reset_cache do
    :persistent_term.erase({__MODULE__, :openssl})
  end

  @doc """
  Sign `pdf` unless the export opted out (`sign: false`), the installation
  flag is off, or the signing tooling is missing/broken. Returns the signed
  PDF bytes, or the original unsigned bytes with a warning log (fail-open).
  """
  def maybe_sign(pdf, opts \\ [])

  def maybe_sign(pdf, opts) when is_binary(pdf) do
    cond do
      Keyword.get(opts, :sign, true) == false ->
        pdf

      not Settings.pdf_signing?() ->
        pdf

      true ->
        try do
          case sign(pdf, opts) do
            {:ok, signed} ->
              signed

            {:error, reason} ->
              log_failure(reason)
              pdf
          end
        rescue
          error ->
            log_failure({:exception, Exception.message(error)})
            pdf
        catch
          kind, reason ->
            log_failure({kind, reason})
            pdf
        end
    end
  end

  defp log_failure(reason) do
    Logger.warning("CV PDF signing failed; serving unsigned PDF: #{inspect(reason)}")
  end

  @doc """
  Sign `pdf` with the configured certificate and key. Returns `{:ok, signed}`
  or `{:error, reason}`; callers that must not fail a download should use
  `maybe_sign/2`.
  """
  def sign(pdf, opts \\ []) when is_binary(pdf) do
    with :ok <- check_pdf_size(pdf),
         {:ok, openssl} <- openssl_opt(opts),
         {:ok, key_path} <- configured_path(opts, :key_path, :key),
         {:ok, cert_path} <- configured_path(opts, :cert_path, :cert),
         {:ok, cms_length} <- measure_cms(openssl, cert_path, key_path),
         {:ok, layout} <- build_placeholder(pdf, cms_length),
         {:ok, der} <- sign_content(openssl, cert_path, key_path, signed_content(layout)),
         :ok <- check_cms_length(byte_size(der), cms_length) do
      {:ok, splice_hex(layout, Base.encode16(der, case: :upper))}
    end
  end

  defp check_pdf_size(pdf) when byte_size(pdf) <= @max_pdf_bytes, do: :ok
  defp check_pdf_size(_pdf), do: {:error, :too_large}

  # ── configuration + OpenSSL CMS ─────────────────────────────────────────

  defp openssl_opt(opts) do
    case Keyword.get(opts, :openssl) do
      nil -> openssl_binary()
      configured -> find_openssl(configured)
    end
  end

  defp openssl_binary do
    key = {__MODULE__, :openssl}

    case :persistent_term.get(key, :unknown) do
      :unknown ->
        configured =
          :vutuv
          |> Application.get_env(__MODULE__, [])
          |> Keyword.get(:openssl, "openssl")

        found =
          case find_openssl(configured) do
            {:ok, path} -> path
            {:error, _reason} -> nil
          end

        :persistent_term.put(key, found)

        if found, do: {:ok, found}, else: {:error, :openssl_missing}

      nil ->
        {:error, :openssl_missing}

      path ->
        {:ok, path}
    end
  end

  defp find_openssl(configured) when is_binary(configured) do
    case System.find_executable(configured) do
      nil -> {:error, :openssl_missing}
      path -> {:ok, Path.expand(path)}
    end
  end

  defp configured_path(opts, key, kind) do
    configured =
      Keyword.get(opts, key) ||
        :vutuv
        |> Application.get_env(__MODULE__, [])
        |> Keyword.get(key)

    case configured do
      path when is_binary(path) and path != "" ->
        expanded = Path.expand(path)

        if File.regular?(expanded), do: {:ok, expanded}, else: {:error, {kind, :missing}}

      _ ->
        {:error, {kind, :not_configured}}
    end
  end

  defp measure_cms(openssl, cert_path, key_path) do
    with {:ok, der} <- run_openssl(openssl, @probe_content, cert_path, key_path) do
      {:ok, byte_size(der)}
    end
  end

  defp sign_content(openssl, cert_path, key_path, content) do
    run_openssl(openssl, content, cert_path, key_path)
  end

  defp run_openssl(openssl, content, cert_path, key_path) do
    dir = tmp_dir()

    try do
      content_path = Path.join(dir, "content.bin")
      out_path = Path.join(dir, "signature.der")

      with :ok <- write_file(content_path, content) do
        args = [
          "cms",
          "-sign",
          "-binary",
          "-signer",
          cert_path,
          "-inkey",
          key_path,
          "-md",
          "sha256",
          "-in",
          content_path,
          "-outform",
          "DER",
          "-out",
          out_path
        ]

        task = Task.async(fn -> System.cmd(openssl, args, cd: dir, stderr_to_stdout: true) end)

        case Task.yield(task, @timeout_ms) || Task.shutdown(task, :brutal_kill) do
          {:ok, {_output, 0}} ->
            case File.read(out_path) do
              {:ok, der} -> {:ok, der}
              {:error, reason} -> {:error, {:no_signature, reason}}
            end

          {:ok, {output, code}} ->
            {:error, {:openssl, code, String.slice(output, 0, 2_000)}}

          nil ->
            {:error, :timeout}
        end
      end
    after
      File.rm_rf(dir)
    end
  end

  defp write_file(path, content) do
    case File.write(path, content) do
      :ok -> :ok
      {:error, reason} -> {:error, {:write_failed, reason}}
    end
  end

  defp tmp_dir do
    dir =
      System.tmp_dir!()
      |> Path.join("vutuv-pdf-sign-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    dir
  end

  defp check_cms_length(actual, expected) when actual == expected, do: :ok
  defp check_cms_length(actual, expected), do: {:error, {:length_mismatch, actual, expected}}

  # ── PDF incremental update ──────────────────────────────────────────────

  defp build_placeholder(pdf, cms_length) do
    with {:ok, old_startxref} <- find_startxref(pdf),
         {:ok, entries, trailer} <- xref_chain(pdf, old_startxref),
         :ok <- ensure_not_encrypted(trailer),
         {:ok, {root_id, root_gen}} <- extract_ref(trailer, "Root"),
         {:ok, old_size} <- extract_size(trailer),
         {:ok, catalog} <- object_value(pdf, entries, root_id),
         :ok <- ensure_dictionary(catalog),
         :ok <- ensure_no_acroform(catalog) do
      field_id = old_size
      sig_id = old_size + 1
      new_size = old_size + 2

      catalog_object =
        object(root_id, root_gen, add_acroform(catalog, field_id))

      field_object = object(field_id, 0, widget_object(sig_id))
      sig_object = object(sig_id, 0, signature_object(cms_length))

      separator = if String.ends_with?(pdf, "\n"), do: "", else: "\n"
      root_offset = byte_size(pdf) + byte_size(separator)
      field_offset = root_offset + byte_size(catalog_object)
      sig_offset = field_offset + byte_size(field_object)
      xref_offset = sig_offset + byte_size(sig_object)

      entries = [
        {root_id, root_gen, root_offset},
        {field_id, 0, field_offset},
        {sig_id, 0, sig_offset}
      ]

      xref = xref_section(entries, trailer, old_startxref, new_size)

      appended =
        separator <>
          catalog_object <>
          field_object <>
          sig_object <>
          xref <>
          "startxref\n" <>
          Integer.to_string(xref_offset) <>
          "\n%%EOF\n"

      placeholder = pdf <> appended
      layout = signature_layout(placeholder, sig_object, sig_offset, cms_length)

      {:ok, Map.put(layout, :placeholder, fill_byte_range(placeholder, layout))}
    else
      {:error, _reason} = error -> error
    end
  end

  defp ensure_not_encrypted(trailer) do
    if Regex.match?(~r/\/Encrypt\b/, trailer), do: {:error, :encrypted_pdf}, else: :ok
  end

  defp ensure_dictionary(dict) do
    if String.starts_with?(dict, "<<") and String.ends_with?(dict, ">>") do
      :ok
    else
      {:error, :catalog_not_dictionary}
    end
  end

  defp ensure_no_acroform(catalog) do
    if Regex.match?(~r/\/AcroForm(?![A-Za-z0-9])/, catalog) do
      {:error, :existing_acroform}
    else
      :ok
    end
  end

  defp object(id, gen, body) do
    "#{id} #{gen} obj\n#{body}\nendobj\n"
  end

  defp add_acroform(catalog, field_id) do
    body = binary_part(catalog, 0, byte_size(catalog) - 2)
    body <> " /AcroForm << /Fields [#{field_id} 0 R] /SigFlags 3 >> >>"
  end

  defp widget_object(sig_id) do
    "<< /Type /Annot /Subtype /Widget /FT /Sig /T (Signature1) " <>
      "/V #{sig_id} 0 R /Rect [0 0 0 0] /F 132 >>"
  end

  defp signature_object(cms_length) do
    zero_hex = String.duplicate("0", cms_length * 2)
    now = DateTime.utc_now() |> Calendar.strftime("D:%Y%m%d%H%M%SZ")

    "<< /Type /Sig /Filter /adbe.pkcs7.detached /SubFilter /adbe.pkcs7.detached " <>
      "/ByteRange #{@byte_range_placeholder} /Contents <#{zero_hex}> /M (#{now}) >>"
  end

  defp xref_section(entries, trailer, old_startxref, new_size) do
    body =
      entries
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.chunk_by(fn {id, _gen, _offset} -> id end)
      |> Enum.map_join(fn [{first_id, _gen, _offset} | _] = chunk ->
        header = "#{first_id} #{length(chunk)}\n"

        lines =
          Enum.map_join(chunk, fn {_id, gen, offset} ->
            off = offset |> Integer.to_string() |> String.pad_leading(10, "0")
            gen_text = gen |> Integer.to_string() |> String.pad_leading(5, "0")
            "#{off} #{gen_text} n \n"
          end)

        header <> lines
      end)

    "xref\n" <>
      body <>
      "trailer\n" <>
      build_trailer(trailer, old_startxref, new_size) <>
      "\n"
  end

  defp build_trailer(original, old_startxref, new_size) do
    root =
      case extract_ref(original, "Root") do
        {:ok, {id, gen}} -> " /Root #{id} #{gen} R"
        _ -> ""
      end

    info =
      case extract_ref(original, "Info") do
        {:ok, {id, gen}} -> " /Info #{id} #{gen} R"
        _ -> ""
      end

    id =
      case extract_id(original) do
        nil -> ""
        value -> " /ID #{value}"
      end

    "<< /Size #{new_size}#{root}#{info}#{id} /Prev #{old_startxref} >>"
  end

  defp signature_layout(placeholder, sig_object, sig_offset, cms_length) do
    byte_range_rel = index_of!(sig_object, @byte_range_placeholder)
    contents_rel = index_of!(sig_object, "/Contents <") + byte_size("/Contents <")
    hex_start = sig_offset + contents_rel
    gap_end = hex_start + cms_length * 2

    %{
      byte_range_start: sig_offset + byte_range_rel,
      hex_start: hex_start,
      gap_start: hex_start,
      gap_end: gap_end,
      total: byte_size(placeholder)
    }
  end

  defp index_of!(binary, needle) do
    case :binary.match(binary, needle) do
      {pos, _len} -> pos
      :nomatch -> raise ArgumentError, "PDF signing marker missing: #{needle}"
    end
  end

  defp fill_byte_range(placeholder, layout) do
    second = layout.gap_start
    third = layout.gap_end
    fourth = layout.total - layout.gap_end

    replacement = "[0 #{pad_number(second)} #{pad_number(third)} #{pad_number(fourth)}]"

    replace_at(
      placeholder,
      layout.byte_range_start,
      byte_size(@byte_range_placeholder),
      replacement
    )
  end

  defp pad_number(value) do
    value
    |> Integer.to_string()
    |> String.pad_leading(10, " ")
  end

  defp signed_content(layout) do
    placeholder = layout.placeholder
    first = binary_part(placeholder, 0, layout.gap_start)
    rest_len = layout.total - layout.gap_end
    second = binary_part(placeholder, layout.gap_end, rest_len)
    first <> second
  end

  defp splice_hex(layout, hex) do
    replace_at(layout.placeholder, layout.hex_start, byte_size(hex), hex)
  end

  defp replace_at(binary, pos, length, replacement)
       when byte_size(replacement) == length do
    before = binary_part(binary, 0, pos)
    after_len = byte_size(binary) - pos - length
    rest = binary_part(binary, pos + length, after_len)
    before <> replacement <> rest
  end

  # ── PDF parsing helpers ─────────────────────────────────────────────────

  defp find_startxref(pdf) do
    case :binary.matches(pdf, "startxref") do
      [] ->
        {:error, :missing_startxref}

      matches ->
        {pos, _len} = List.last(matches)

        case read_uint(pdf, pos + byte_size("startxref")) do
          {:ok, offset, _end} when offset >= 0 and offset < byte_size(pdf) -> {:ok, offset}
          _ -> {:error, :bad_startxref}
        end
    end
  end

  defp xref_chain(pdf, offset, seen \\ MapSet.new()) do
    if MapSet.member?(seen, offset) do
      {:error, :xref_cycle}
    else
      with {:ok, entries, trailer} <- parse_xref_section(pdf, offset) do
        entries = merge_hybrid_xref_stm(pdf, entries, trailer)
        entries = xref_entries_with_prev(pdf, entries, trailer, MapSet.put(seen, offset))
        {:ok, entries, trailer}
      end
    end
  end

  defp xref_entries_with_prev(pdf, entries, trailer, seen) do
    case extract_int_value(trailer, "Prev") do
      nil ->
        entries

      prev ->
        case xref_chain(pdf, prev, seen) do
          {:ok, older, _older_trailer} -> Map.merge(older, entries)
          {:error, _reason} -> entries
        end
    end
  end

  defp parse_xref_section(pdf, offset) do
    pos = skip_ws(pdf, offset)

    if starts_with_at?(pdf, pos, "xref") do
      parse_classic_xref(pdf, pos)
    else
      parse_xref_stream(pdf, pos)
    end
  end

  defp merge_hybrid_xref_stm(pdf, entries, trailer) do
    case extract_int_value(trailer, "XRefStm") do
      nil ->
        entries

      offset ->
        case parse_xref_section(pdf, offset) do
          {:ok, stm_entries, _stm_trailer} -> Map.merge(stm_entries, entries)
          {:error, _reason} -> entries
        end
    end
  end

  defp parse_classic_xref(pdf, pos) do
    after_xref = pos + byte_size("xref")

    with {:ok, trailer_pos} <- find_after(pdf, after_xref, "trailer"),
         section = binary_part(pdf, after_xref, trailer_pos - after_xref),
         entries = parse_classic_entries(section),
         {:ok, trailer, _end} <- take_value_at(pdf, trailer_pos + byte_size("trailer")) do
      {:ok, entries, trailer}
    end
  end

  defp parse_classic_entries(section) do
    section
    |> String.split(~r/\r\n|\r|\n/, trim: true)
    |> Enum.reduce({0, %{}}, &classic_entry/2)
    |> elem(1)
  end

  defp classic_entry(line, {cursor, acc}) do
    trimmed = String.trim(line)

    cond do
      trimmed == "" or trimmed == "xref" ->
        {cursor, acc}

      Regex.match?(~r/^\d+\s+\d+$/, trimmed) ->
        [start | _] = String.split(trimmed, ~r/\s+/, trim: true)
        {String.to_integer(start), acc}

      true ->
        classic_xref_entry(trimmed, cursor, acc)
    end
  end

  defp classic_xref_entry(trimmed, cursor, acc) do
    case Regex.run(~r/^(\d+)\s+(\d+)\s+([nf])$/, trimmed) do
      [_, offset, gen, "n"] ->
        entry = {:offset, String.to_integer(offset), String.to_integer(gen)}
        {cursor + 1, Map.put(acc, cursor, entry)}

      _ ->
        {cursor + 1, acc}
    end
  end

  defp parse_xref_stream(pdf, pos) do
    with {:ok, _id, _gen, pos2} <- parse_indirect_header(pdf, pos),
         {:ok, dict, pos3} <- take_value_at(pdf, pos2),
         {:ok, data_start} <- stream_data_start(pdf, pos3),
         {:ok, length} <- stream_length(pdf, %{}, dict, data_start),
         :ok <- check_stream_bounds(pdf, data_start, length),
         raw = binary_part(pdf, data_start, length),
         {:ok, bytes} <- decode_stream(dict, raw),
         {:ok, entries} <- parse_xref_stream_rows(dict, bytes) do
      {:ok, entries, dict}
    end
  end

  defp parse_xref_stream_rows(dict, bytes) do
    case extract_int_array(dict, "W") do
      [w1, w2, w3] ->
        size = extract_int_value(dict, "Size")
        index = extract_int_array(dict, "Index") || if(size, do: [0, size])

        if is_list(index) and rem(length(index), 2) == 0 and w1 + w2 + w3 > 0 do
          parse_xref_rows_by_index(bytes, {w1, w2, w3}, index)
        else
          {:error, :bad_xref_stream_dict}
        end

      _ ->
        {:error, :bad_xref_widths}
    end
  end

  defp parse_xref_rows_by_index(bytes, widths, index) do
    index
    |> Enum.chunk_every(2)
    |> Enum.reduce_while({:ok, %{}, 0}, fn [start, count], {:ok, acc, pos} ->
      case parse_xref_rows(bytes, pos, widths, start, count, acc) do
        {:ok, acc, pos2} -> {:cont, {:ok, acc, pos2}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, entries, _pos} -> {:ok, entries}
      {:error, _reason} = error -> error
    end
  end

  defp parse_xref_rows(_bytes, pos, _widths, _start, 0, acc), do: {:ok, acc, pos}

  defp parse_xref_rows(bytes, pos, {w1, w2, w3}, start, count, acc) do
    row_size = w1 + w2 + w3

    if pos + row_size > byte_size(bytes) do
      {:error, :truncated_xref_stream}
    else
      row = binary_part(bytes, pos, row_size)
      type = if w1 == 0, do: 1, else: read_be(row, 0, w1)
      field2 = read_be(row, w1, w2)
      field3 = read_be(row, w1 + w2, w3)

      next_acc =
        case type do
          1 -> Map.put(acc, start, {:offset, field2, field3})
          2 -> Map.put(acc, start, {:objstm, field2, field3})
          _ -> acc
        end

      parse_xref_rows(bytes, pos + row_size, {w1, w2, w3}, start + 1, count - 1, next_acc)
    end
  end

  defp read_be(_binary, _offset, 0), do: 0

  defp read_be(binary, offset, len) do
    binary |> binary_part(offset, len) |> :binary.decode_unsigned()
  end

  defp object_value(pdf, entries, id) do
    case Map.get(entries, id) do
      {:offset, offset, _gen} ->
        direct_object_value(pdf, id, offset)

      {:objstm, stream_id, _index} ->
        object_from_objstm(pdf, entries, stream_id, id)

      _ ->
        {:error, :object_not_found}
    end
  end

  defp direct_object_value(pdf, id, offset) do
    with {:ok, oid, _gen, pos} <- parse_indirect_header(pdf, offset),
         true <- oid == id,
         {:ok, value, _end} <- take_value_at(pdf, pos) do
      {:ok, value}
    else
      false -> {:error, :object_id_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp object_from_objstm(pdf, entries, stream_id, id) do
    with {:ok, {:offset, offset, _gen}} <- Map.fetch(entries, stream_id),
         {:ok, dict, data} <- stream_at(pdf, entries, offset),
         {:ok, first} <- extract_required_int(dict, "First") do
      objstm_object_at(data, first, id)
    else
      {:ok, _other} -> {:error, :bad_objstm}
      {:error, _reason} = error -> error
    end
  end

  defp objstm_object_at(data, first, id) do
    header = binary_part(data, 0, min(first, byte_size(data)))
    pairs = parse_objstm_header(header)

    case Enum.find(pairs, fn {objnum, _offset} -> objnum == id end) do
      {_objnum, rel_offset} -> object_at_offset(data, first + rel_offset)
      nil -> {:error, :objstm_index_missing}
    end
  end

  defp object_at_offset(data, start) do
    if start < byte_size(data) do
      case take_value_at(data, start) do
        {:ok, value, _end} -> {:ok, value}
        {:error, _reason} -> {:error, :bad_objstm_object}
      end
    else
      {:error, :bad_objstm_object}
    end
  end

  defp parse_objstm_header(header) do
    header
    |> String.split(~r/\s+/, trim: true)
    |> Enum.flat_map(fn token ->
      case Integer.parse(token) do
        {number, ""} -> [number]
        _ -> []
      end
    end)
    |> Enum.chunk_every(2)
    |> Enum.flat_map(fn
      [objnum, offset] -> [{objnum, offset}]
      _ -> []
    end)
  end

  defp extract_required_int(dict, key) do
    case extract_int_value(dict, key) do
      nil -> {:error, {:missing_integer, key}}
      value -> {:ok, value}
    end
  end

  defp stream_at(pdf, entries, offset) do
    with {:ok, _id, _gen, pos} <- parse_indirect_header(pdf, offset),
         {:ok, dict, pos2} <- take_value_at(pdf, pos),
         {:ok, data_start} <- stream_data_start(pdf, pos2),
         {:ok, length} <- stream_length(pdf, entries, dict, data_start),
         :ok <- check_stream_bounds(pdf, data_start, length),
         raw = binary_part(pdf, data_start, length),
         {:ok, bytes} <- decode_stream(dict, raw) do
      {:ok, dict, bytes}
    end
  end

  defp stream_data_start(pdf, pos) do
    pos = skip_ws(pdf, pos)
    size = byte_size(pdf)

    if starts_with_at?(pdf, pos, "stream") do
      after_keyword = pos + byte_size("stream")

      cond do
        after_keyword + 1 < size and binary_part(pdf, after_keyword, 2) == "\r\n" ->
          {:ok, after_keyword + 2}

        after_keyword < size and binary_part(pdf, after_keyword, 1) in ["\n", "\r"] ->
          {:ok, after_keyword + 1}

        true ->
          {:ok, after_keyword}
      end
    else
      {:error, :stream_missing}
    end
  end

  defp stream_length(pdf, entries, dict, data_start) do
    case extract_int_value(dict, "Length") do
      length when is_integer(length) and length >= 0 ->
        {:ok, length}

      _ ->
        indirect_stream_length(pdf, entries, dict, data_start)
    end
  end

  defp indirect_stream_length(pdf, entries, dict, data_start) do
    case extract_ref(dict, "Length") do
      {:ok, {id, _gen}} ->
        case indirect_object_length(pdf, entries, id) do
          {:ok, length} -> {:ok, length}
          _ -> fallback_stream_length(pdf, data_start)
        end

      _ ->
        fallback_stream_length(pdf, data_start)
    end
  end

  defp indirect_object_length(pdf, entries, id) do
    with {:ok, value} <- object_value(pdf, entries, id),
         {:ok, length, _end} <- read_uint(value, 0) do
      {:ok, length}
    end
  end

  defp check_stream_bounds(pdf, data_start, length) do
    if data_start + length <= byte_size(pdf), do: :ok, else: {:error, :bad_stream_length}
  end

  defp fallback_stream_length(pdf, data_start) do
    scope = {data_start, byte_size(pdf) - data_start}

    case :binary.match(pdf, "endstream", scope: scope) do
      {pos, _len} ->
        raw_len = pos - data_start

        cond do
          raw_len >= 2 and binary_part(pdf, data_start + raw_len - 2, 2) == "\r\n" ->
            {:ok, raw_len - 2}

          raw_len >= 1 and binary_part(pdf, data_start + raw_len - 1, 1) in ["\n", "\r"] ->
            {:ok, raw_len - 1}

          true ->
            {:ok, raw_len}
        end

      :nomatch ->
        {:error, :missing_endstream}
    end
  end

  defp decode_stream(dict, raw) do
    case filter_name(dict) do
      nil ->
        decode_predictor(dict, raw)

      name when name in ["FlateDecode", "Fl"] ->
        case safe_uncompress(raw) do
          {:ok, bytes} -> decode_predictor(dict, bytes)
          {:error, _reason} = error -> error
        end

      _other ->
        {:error, :unsupported_filter}
    end
  end

  defp safe_uncompress(raw) do
    {:ok, :zlib.uncompress(raw)}
  rescue
    _ -> {:error, :bad_flate_stream}
  catch
    _, _ -> {:error, :bad_flate_stream}
  end

  defp decode_predictor(dict, bytes) do
    predictor = extract_int_value(dict, "Predictor")
    columns = extract_int_value(dict, "Columns")

    cond do
      predictor in [10, 11, 12, 13, 14, 15] and is_integer(columns) and columns > 0 ->
        png_unpredict(bytes, columns)

      predictor in [nil, 1] ->
        {:ok, bytes}

      true ->
        {:error, :unsupported_predictor}
    end
  end

  defp filter_name(dict) do
    case Regex.run(~r/\/Filter\s*(?:\[\s*)?\/([A-Za-z0-9]+)/, dict) do
      [_, name] -> name
      _ -> nil
    end
  end

  defp png_unpredict(bytes, columns) do
    row_size = columns + 1

    if rem(byte_size(bytes), row_size) != 0 do
      {:error, :bad_png_predictor}
    else
      rows =
        for <<row::binary-size(^row_size) <- bytes>> do
          row
        end

      {out, _prev} =
        Enum.map_reduce(rows, :binary.copy(<<0>>, columns), fn <<filter, data::binary>>, prev ->
          row = png_row(filter, data, prev)
          {row, row}
        end)

      {:ok, IO.iodata_to_binary(out)}
    end
  end

  defp png_row(filter, data, prev) do
    bytes = :binary.bin_to_list(data)
    prev_bytes = :binary.bin_to_list(prev)
    :binary.list_to_bin(png_predict(filter, bytes, prev_bytes))
  end

  defp png_predict(0, bytes, _prev), do: bytes

  defp png_predict(1, bytes, _prev) do
    {out, _left} =
      Enum.map_reduce(bytes, 0, fn byte, left ->
        value = rem(byte + left, 256)
        {value, value}
      end)

    out
  end

  defp png_predict(2, bytes, prev), do: Enum.zip_with(bytes, prev, &rem(&1 + &2, 256))

  defp png_predict(3, bytes, prev) do
    bytes
    |> Enum.with_index()
    |> Enum.map(fn {byte, i} ->
      left = if i > 0, do: Enum.at(bytes, i - 1), else: 0
      up = Enum.at(prev, i)
      rem(byte + div(left + up, 2), 256)
    end)
  end

  defp png_predict(4, bytes, prev) do
    bytes
    |> Enum.with_index()
    |> Enum.map(fn {byte, i} ->
      left = if i > 0, do: Enum.at(bytes, i - 1), else: 0
      up = Enum.at(prev, i)
      up_left = if i > 0, do: Enum.at(prev, i - 1), else: 0
      predictor = paeth(left, up, up_left)
      rem(byte + predictor, 256)
    end)
  end

  defp png_predict(_filter, bytes, _prev), do: bytes

  defp paeth(left, up, up_left) do
    p = left + up - up_left
    pa = abs(p - left)
    pb = abs(p - up)
    pc = abs(p - up_left)

    cond do
      pa <= pb and pa <= pc -> left
      pb <= pc -> up
      true -> up_left
    end
  end

  # ── PDF value extraction ────────────────────────────────────────────────

  defp extract_id(dict) do
    case :binary.match(dict, "/ID") do
      {pos, 3} ->
        case take_value_at(dict, pos + 3) do
          {:ok, value, _end} -> value
          _ -> nil
        end

      :nomatch ->
        nil
    end
  end

  defp extract_ref(dict, key) do
    pattern = ~r/\/#{key}(?![A-Za-z0-9])\s+(\d+)\s+(\d+)\s+R\b/

    case Regex.run(pattern, dict) do
      [_, id, gen] -> {:ok, {String.to_integer(id), String.to_integer(gen)}}
      _ -> {:error, {:missing_ref, key}}
    end
  end

  defp extract_size(dict) do
    case extract_int_value(dict, "Size") do
      nil -> {:error, :missing_size}
      size -> {:ok, size}
    end
  end

  defp extract_int_array(dict, key) do
    pattern = ~r/\/#{key}(?![A-Za-z0-9])\s*\[\s*([^\]]*)\]/

    case Regex.run(pattern, dict) do
      [_, body] ->
        ~r/\d+/
        |> Regex.scan(body)
        |> Enum.map(fn [digit] -> String.to_integer(digit) end)

      _ ->
        nil
    end
  end

  defp extract_int_value(dict, key) do
    pattern = ~r/\/#{key}(?![A-Za-z0-9])\s+(-?\d+)/

    case Regex.run(pattern, dict) do
      [_, value] -> String.to_integer(value)
      _ -> nil
    end
  end

  # ── low-level PDF token scanner ─────────────────────────────────────────

  defp find_after(pdf, start, needle) do
    size = byte_size(pdf)

    if start >= size do
      {:error, :not_found}
    else
      case :binary.match(pdf, needle, scope: {start, size - start}) do
        {pos, _len} -> {:ok, pos}
        :nomatch -> {:error, :not_found}
      end
    end
  end

  defp take_value_at(binary, pos) do
    start = skip_ws(binary, pos)

    if start >= byte_size(binary) do
      {:error, :unexpected_eof}
    else
      finish = scan_value(binary, start)

      if finish <= start do
        {:error, :bad_value}
      else
        {:ok, binary_part(binary, start, finish - start), finish}
      end
    end
  end

  defp parse_indirect_header(pdf, pos) do
    with {:ok, id, p1} <- read_uint(pdf, pos),
         {:ok, gen, p2} <- read_uint(pdf, p1),
         p3 = skip_ws(pdf, p2),
         true <- starts_with_at?(pdf, p3, "obj") do
      {:ok, id, gen, p3 + byte_size("obj")}
    else
      false -> {:error, :missing_obj_keyword}
      {:error, _reason} = error -> error
    end
  end

  defp read_uint(binary, pos) do
    pos = skip_ws(binary, pos)
    {value, end_pos} = read_digits(binary, pos, 0, false)

    if value == nil do
      {:error, :no_number}
    else
      {:ok, value, end_pos}
    end
  end

  defp read_digits(binary, pos, acc, seen) when pos >= byte_size(binary) do
    if seen, do: {acc, pos}, else: {nil, pos}
  end

  defp read_digits(binary, pos, acc, seen) do
    case :binary.at(binary, pos) do
      digit when digit in ?0..?9 ->
        read_digits(binary, pos + 1, acc * 10 + (digit - ?0), true)

      _ ->
        if seen, do: {acc, pos}, else: {nil, pos}
    end
  end

  defp skip_ws(binary, pos) do
    size = byte_size(binary)

    if pos >= size do
      pos
    else
      case :binary.at(binary, pos) do
        byte when byte in [?\s, ?\t, ?\n, ?\r, ?\f, ?\0] ->
          skip_ws(binary, pos + 1)

        ?% ->
          skip_comment(binary, pos + 1)

        _ ->
          pos
      end
    end
  end

  defp skip_comment(binary, pos) do
    size = byte_size(binary)

    if pos >= size do
      pos
    else
      case :binary.at(binary, pos) do
        byte when byte in [?\n, ?\r] -> skip_ws(binary, pos + 1)
        _ -> skip_comment(binary, pos + 1)
      end
    end
  end

  defp scan_value(binary, pos) do
    pos = skip_ws(binary, pos)
    size = byte_size(binary)

    if pos >= size do
      pos
    else
      cond do
        starts_with_at?(binary, pos, "<<") -> scan_dict(binary, pos + 2)
        :binary.at(binary, pos) == ?[ -> scan_array(binary, pos + 1)
        :binary.at(binary, pos) == ?( -> scan_literal(binary, pos + 1, 1)
        :binary.at(binary, pos) == ?< -> scan_hex_string(binary, pos + 1)
        :binary.at(binary, pos) == ?/ -> scan_name(binary, pos + 1)
        true -> scan_scalar(binary, pos)
      end
    end
  end

  defp scan_dict(binary, pos) do
    pos = skip_ws(binary, pos)
    size = byte_size(binary)

    cond do
      pos >= size -> pos
      starts_with_at?(binary, pos, ">>") -> pos + 2
      true -> scan_dict(binary, next_scan_position(binary, pos))
    end
  end

  defp scan_array(binary, pos) do
    pos = skip_ws(binary, pos)
    size = byte_size(binary)

    cond do
      pos >= size -> pos
      :binary.at(binary, pos) == ?] -> pos + 1
      true -> scan_array(binary, next_scan_position(binary, pos))
    end
  end

  # A malformed token that scans to nowhere (a lone delimiter inside a
  # dictionary, say) would otherwise loop forever; skip the byte instead.
  defp next_scan_position(binary, pos) do
    case scan_value(binary, pos) do
      next when next > pos -> next
      _ -> pos + 1
    end
  end

  defp scan_literal(_binary, pos, 0), do: pos

  defp scan_literal(binary, pos, depth) do
    if pos >= byte_size(binary) do
      pos
    else
      case :binary.at(binary, pos) do
        ?\\ -> scan_literal(binary, min(pos + 2, byte_size(binary)), depth)
        ?( -> scan_literal(binary, pos + 1, depth + 1)
        ?) -> scan_literal(binary, pos + 1, depth - 1)
        _ -> scan_literal(binary, pos + 1, depth)
      end
    end
  end

  defp scan_hex_string(binary, pos) do
    size = byte_size(binary)

    if pos >= size do
      pos
    else
      case :binary.match(binary, ">", scope: {pos, size - pos}) do
        {end_pos, _len} -> end_pos + 1
        :nomatch -> size
      end
    end
  end

  defp scan_name(binary, pos) do
    size = byte_size(binary)

    if pos >= size do
      pos
    else
      if delimiter?(:binary.at(binary, pos)) do
        pos
      else
        scan_name(binary, pos + 1)
      end
    end
  end

  defp scan_scalar(binary, pos) do
    start = pos
    finish = scan_scalar_loop(binary, pos)
    if finish == start, do: min(start + 1, byte_size(binary)), else: finish
  end

  defp scan_scalar_loop(binary, pos) do
    size = byte_size(binary)

    if pos >= size do
      pos
    else
      byte = :binary.at(binary, pos)

      if delimiter?(byte) do
        pos
      else
        scan_scalar_loop(binary, pos + 1)
      end
    end
  end

  defp delimiter?(byte) do
    byte in [?\s, ?\t, ?\n, ?\r, ?\f, ?\0, ?(, ?), ?<, ?>, ?[, ?], ?{, ?}, ?/, ?%]
  end

  defp starts_with_at?(binary, pos, prefix) do
    prefix_len = byte_size(prefix)

    pos >= 0 and pos + prefix_len <= byte_size(binary) and
      binary_part(binary, pos, prefix_len) == prefix
  end
end
