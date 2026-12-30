defmodule VutuvWeb.MarkdownLieTest do
  @moduledoc """
  Phase 4g: the exaggeration mark, `!!text!!` and `<lie>text</lie>`, normalized
  to one representation and rendered visibly marked on the site, plain in
  exports.

  DB-free on purpose (like `markdown_test.exs`): none of these bodies carries an
  `@handle` or a `#hashtag`, so `linkify_entities/1` never reaches the repo.
  """
  use ExUnit.Case, async: true

  alias VutuvWeb.Markdown
  alias VutuvWeb.Markdown.Lie

  defp render(text), do: text |> Markdown.render() |> Phoenix.HTML.safe_to_string()

  defp render_strip(text),
    do: text |> Markdown.render(lie: :strip) |> Phoenix.HTML.safe_to_string()

  defp render_hide(text),
    do: text |> Markdown.render(lie: :hide) |> Phoenix.HTML.safe_to_string()

  defp marked?(html), do: html =~ "markdown__lie"

  defp no_marker_leak?(html), do: not String.contains?(html, "VUTUVLIE")

  describe "the site rendering" do
    test "!!text!! renders as a marked span" do
      html = render("Ein Satz mit !!übertriebenen Angaben!! END.")

      assert marked?(html)
      assert html =~ "übertriebenen Angaben"
      assert html =~ ~s(title=")
      # The sentence around the span survives.
      assert html =~ "Ein Satz mit"
      assert html =~ "END."
      # Neither the syntax nor the internal marker is visible.
      refute html =~ "!!"
      assert no_marker_leak?(html)
    end

    test "<lie>text</lie> renders the same mark" do
      html = render("Ein Satz mit <lie>übertriebenen Angaben</lie> END.")

      assert marked?(html)
      assert html =~ "übertriebenen Angaben"
      refute html =~ "<lie>"
      assert no_marker_leak?(html)
    end

    test "the tag syntax is case-insensitive" do
      assert marked?(render("vor <LIE>gesagt</LIE> nach"))
      assert marked?(render("vor <Lie>gesagt</Lie> nach"))
    end

    test "Markdown inside the span still renders" do
      html = render("!!**bold** text!!")

      assert marked?(html)
      assert html =~ "<strong>bold</strong>"
    end

    test "a nested span marks once, around the whole" do
      html = render("!!<lie>text</lie>!!")

      assert html =~ "text"
      # One span, not two nested ones and not a leaked marker.
      assert length(Regex.scan(~r/class="markdown__lie"/, html)) == 1
      assert no_marker_leak?(html)
    end

    test "the mark survives alongside the rest of the pipeline" do
      html = render("Siehe **fett** und !!wichtig!!.\n\n- !!Punkt!!")

      assert html =~ "<strong>fett</strong>"
      assert length(Regex.scan(~r/markdown__lie"/, html)) == 2
      assert no_marker_leak?(html)
    end

    test "<larp>text</larp> renders the same mark with the larp flavour" do
      html = render("Ein Satz mit <larp>zehnfachem Gehalt</larp> END.")

      assert html =~ "markdown__lie"
      assert html =~ "markdown__lie--larp"
      assert html =~ "zehnfachem Gehalt"
      refute html =~ "<larp>"
      assert no_marker_leak?(html)
    end

    test "the larp tag is case-insensitive and nests" do
      assert render("vor <LARP>gesagt</LARP> nach") =~ "markdown__lie--larp"
      html = render("!!<larp>text</larp>!!")

      assert length(Regex.scan(~r/markdown__lie--larp/, html)) == 1
      assert no_marker_leak?(html)
    end
  end

  describe "the rules" do
    test "a space just inside a delimiter is prose, not a mark" do
      html = render("!! nicht markiert !!")

      refute marked?(html)
      assert html =~ "nicht markiert"
    end

    test "a span never crosses a newline" do
      html = render("!!erste Zeile\nzweite Zeile!!")

      refute marked?(html)
      assert html =~ "erste Zeile"
      assert html =~ "zweite Zeile"
    end

    test "code is sample text" do
      refute_marked("`!!x!!`")
      refute_marked("``\n!!x!!\n``")
      assert render("`!!x!!`") =~ "!!x!!"
    end

    test "an unclosed tag stays as typed text" do
      html = render("Ein <lie>offener Satz")

      refute marked?(html)
      # Escaped like any other raw HTML, never a live tag.
      refute html =~ "<lie>"
      assert no_marker_leak?(html)
    end

    test "a span wider than the cap stays literal" do
      long = String.duplicate("a", 501)
      html = render("!!#{long}!!")

      refute marked?(html)
      assert html =~ long
    end

    test "a hostile span is sanitized like any other body" do
      html = render("!!<script>alert(1)</script>!!")

      refute html =~ "<script>"
      assert no_marker_leak?(html)
    end

    test "a typed marker cannot collide with a real one" do
      # The nonce is per render, so a literal marker in the text is just text.
      html = render("VUTUVLIEODEADBEEF VUTUVLIECDEADBEEF !!echt!!")

      assert marked?(html)
      assert html =~ "VUTUVLIEODEADBEEF"
    end
  end

  defp refute_marked(text) do
    refute marked?(render(text)), "expected no mark in: #{text}"
  end

  describe "export rendering" do
    test "lie: :strip renders the plain text with no mark" do
      html = render_strip("Ein Satz mit !!übertriebenen Angaben!! END.")

      refute marked?(html)
      assert html =~ "übertriebenen Angaben"
      refute html =~ "!!"
      assert no_marker_leak?(html)
    end

    test "the tag syntax strips too" do
      html = render_strip("Ein Satz mit <lie>Angaben</lie> END.")

      refute marked?(html)
      assert html =~ "Angaben"
      assert no_marker_leak?(html)
    end

    test "nesting strips to one plain span" do
      html = render_strip("!!<lie>text</lie>!!")

      refute marked?(html)
      assert html =~ "text"
      assert no_marker_leak?(html)
    end

    test "lie: :hide drops the span and its text, for every syntax" do
      html =
        render_hide(
          "Ein Satz mit !!übertriebenen Angaben!! und <larp>zehnfachem Gehalt</larp> END."
        )

      refute marked?(html)
      refute html =~ "übertriebenen Angaben"
      refute html =~ "zehnfachem Gehalt"
      assert html =~ "Ein Satz mit"
      assert html =~ "END."
      assert no_marker_leak?(html)
    end

    test "hide leaves code and prose outside the span alone" do
      html = render_hide("Code `!!x!!` und !!geheim!! bleiben getrennt.")
      # The whole sentence outside the span survives; the code span's raw
      # syntax is sample text and is shown verbatim.
      assert html =~ ~s(Code <code class="inline">!!x!!</code> und)
      assert html =~ "bleiben getrennt."
      refute html =~ "geheim!!"
      refute html =~ "geheim"
    end

    test "nested hide drops the whole span" do
      html = render_hide("vor !!<lie>geheim</lie>!! nach")

      refute html =~ "geheim"
      assert html =~ "vor"
      assert html =~ "nach"
    end
  end

  describe "Lie.strip/1 for the source-emitting renderers" do
    test "every syntax loses its markers and keeps its text" do
      assert Lie.strip("!!wichtig!! und <lie>gesagt</lie> und <larp>erfunden</larp>") ==
               "wichtig und gesagt und erfunden"
    end

    test "nesting resolves inward-out" do
      assert Lie.strip("!!<lie>text</lie>!!") == "text"
      assert Lie.strip("!!<larp>text</larp>!!") == "text"
    end

    test "code regions are left alone" do
      assert Lie.strip("`!!x!!` und !!echt!!") == "`!!x!!` und echt"
      assert Lie.strip("```\n!!x!!\n```") == "```\n!!x!!\n```"
    end

    test "prose that is not a span is untouched" do
      assert Lie.strip("Wirklich !! nicht markiert !!") == "Wirklich !! nicht markiert !!"
      assert Lie.strip("Ein <lie>offener Satz") == "Ein <lie>offener Satz"
      assert Lie.strip("ganz normal") == "ganz normal"
    end

    test "nil and non-binaries pass through" do
      assert Lie.strip(nil) == nil
    end
  end

  describe "Lie.hide/1" do
    test "drops every syntax's span and its text" do
      assert Lie.hide("A !!geheim!! B <lie>weg</lie> C <larp>auch weg</larp> D.") == "A  B  C  D."
    end

    test "nested spans vanish whole" do
      assert Lie.hide("vor !!<lie>geheim</lie>!! nach") == "vor  nach"
    end

    test "code regions are left alone" do
      assert Lie.hide("`!!x!!` und !!echt!!") == "`!!x!!` und "
      assert Lie.hide("```\n!!x!!\n```") == "```\n!!x!!\n```"
    end

    test "prose that is not a span is untouched" do
      assert Lie.hide("Wirklich !! nicht markiert !!") == "Wirklich !! nicht markiert !!"
      assert Lie.hide("Ein <lie>offener Satz") == "Ein <lie>offener Satz"
      assert Lie.hide(nil) == nil
    end
  end

  describe "fuzz" do
    # Delimiter soup: the parser must neither crash nor leak a marker, whatever
    # the delimiters are balanced or not.
    @soups [
      "!!",
      "!!!!",
      "!! !!",
      "!!!!!",
      "<lie>",
      "</lie>",
      "<lie></lie>",
      "!!<lie>!!</lie>!!",
      "!!a!!b!!c!!",
      "<lie>a<lie>b</lie>c</lie>",
      "!!!a!!!",
      "!!\n!!",
      "<lie>a\nb</lie>",
      String.duplicate("!!", 200),
      String.duplicate("<lie>x</lie>", 200),
      "<larp>x</larp>",
      "<larp></larp>",
      "!!<larp>!!</larp>!!",
      "<larp><larp>x</larp></larp>",
      String.duplicate("a", 5000) <> "!!x!!"
    ]

    test "no crash, no marker leak, in every mode" do
      for soup <- @soups do
        html = render(soup)
        assert no_marker_leak?(html), "marker leaked for: #{inspect(String.slice(soup, 0, 40))}"

        stripped = render_strip(soup)

        assert no_marker_leak?(stripped),
               "marker leaked (strip) for: #{inspect(String.slice(soup, 0, 40))}"

        hidden = render_hide(soup)

        assert no_marker_leak?(hidden),
               "marker leaked (hide) for: #{inspect(String.slice(soup, 0, 40))}"

        # And the source-level rewrites agree with the pipeline.
        assert no_marker_leak?(Lie.strip(soup))
        assert no_marker_leak?(Lie.hide(soup))
      end
    end

    test "a marked span never swallows the rest of the body" do
      for soup <- @soups do
        html = render(soup <> "\n\nDanach noch ein Satz.")
        assert html =~ "Danach noch ein Satz."
      end
    end
  end
end
