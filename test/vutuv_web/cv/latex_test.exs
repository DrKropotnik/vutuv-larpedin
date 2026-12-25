defmodule VutuvWeb.CV.LatexTest do
  use ExUnit.Case, async: true

  alias VutuvWeb.CV.Latex

  defp cv(overrides \\ %{}) do
    Map.merge(
      %{
        name: "Erika Beispiel",
        headline: nil,
        email: nil,
        phone: nil,
        profile_url: nil,
        address_lines: [],
        birthdate: nil,
        sections: [
          %{
            heading: "Experience",
            entries: [
              %{
                role: "Engineer",
                period: "2020 - 2021",
                description: nil
              }
            ]
          }
        ],
        skills: [],
        qualifications: [],
        languages: [],
        publications: [],
        links: [],
        social_media: [],
        lie: :strip
      },
      overrides
    )
  end

  describe "escape/1" do
    test "escapes the ten ASCII TeX syntax specials" do
      assert Latex.escape("\\ { } $ & # ^ _ % ~") ==
               ~S(\textbackslash{} \{ \} \$ \& \# \textasciicircum{} \_ \% \textasciitilde{})
    end

    test "keeps ASCII quotes, comparison signs and bars as commands" do
      assert Latex.escape(~s('a' "b" `c` <d> |)) ==
               ~S(\textquotesingle{}a\textquotesingle{} \textquotedbl{}b\textquotedbl{} \textasciigrave{}c\textasciigrave{} \textless{}d\textgreater{} \textbar{})
    end

    test "turns dashes, ellipsis and bullets into typographic commands" do
      assert Latex.escape("a-b – — … · •") ==
               ~S(a-b \textendash{} \textemdash{} \textellipsis{} \textperiodcentered{} \textbullet{})
    end

    test "encodes typographic quotes and currency/legal symbols" do
      assert Latex.escape("„x“ ‘y’ «z» € £ © ® ™ ° § ±") ==
               ~S(\quotedblbase{}x\textquotedblleft{} \textquoteleft{}y\textquoteright{} \guillemotleft{}z\guillemotright{} \texteuro{} \pounds{} \textcopyright{} \textregistered{} \texttrademark{} \textdegree{} \textsection{} \textpm{})
    end

    test "rebuilds accented Latin letters from accent commands" do
      assert Latex.escape("äöüÄÖÜéèêëçñůř") ==
               ~S(\"{a}\"{o}\"{u}\"{A}\"{O}\"{U}\'{e}\`{e}\^{e}\"{e}\c{c}\~{n}\r{u}\v{r})
    end

    test "uses dotless i and j under accents" do
      assert Latex.escape("íîïĵ") == ~S(\'{\i}\^{\i}\"{\i}\^{\j})
    end

    test "encodes non-decomposing letters" do
      assert Latex.escape("ß æ œ ø ł đ ð þ") ==
               ~S(\ss{} \ae{} \oe{} \o{} \l{} \dj{} \dh{} \th{})
    end

    test "keeps non-Latin characters raw for the fontspec preamble" do
      assert Latex.escape("🚀 日本 Ωmega") == "🚀 日本 Ωmega"
    end
  end

  describe "render/1" do
    test "uses real sections styled with titlesec and hyperref bookmarks" do
      tex = Latex.render(cv())

      assert tex =~ ~S(\usepackage{titlesec})
      assert tex =~ ~S(\usepackage[hidelinks]{hyperref})
      assert tex =~ ~S(\setcounter{secnumdepth}{0})

      assert tex =~
               ~S(\titleformat{\section}{\Large\bfseries}{}{0pt}{}[\vspace{1pt}\titlerule[0.4pt]])

      assert tex =~ ~S(\titlespacing*{\section}{0pt}{10pt}{6pt})
      assert tex =~ "\\section{Experience}\n\\nopagebreak\n\\textbf{Engineer}"

      # hyperref owns the PDF outline; no manual counters or bookmarks.
      refute tex =~ "\\cvsection"
      refute tex =~ "\\cventry"
      refute tex =~ "\\newcounter"
      refute tex =~ "\\pdfbookmark"

      assert tex =~
               "\\textbf{Engineer}\\nobreak\\hfill\\mbox{\\small 2020 \\textendash{} 2021}\\par"

      assert tex =~ "\\section{Experience}"
    end

    test "section headings keep escaped text and are never uppercased" do
      sections = [%{heading: "Certificates & Licenses", entries: []}]
      tex = Latex.render(cv(%{sections: sections}))

      assert tex =~ ~S(\section{Certificates \& Licenses})
      # The user's hard rule (todo #14): never \MakeUppercase section headings.
      refute tex =~ "MakeUppercase"
      assert tex =~ ~S(\titleformat{\section}{\Large\bfseries})
    end

    test "is ragged-right globally and justifies only the masthead header block" do
      tex = Latex.render(cv())

      assert tex =~ ~S(\usepackage{ragged2e})
      assert tex =~ ~S(\raggedright)

      assert tex =~
               "\\newenvironment{cvheader}{%\n  \\par\\begingroup\n  \\hyphenpenalty=1000\n  \\exhyphenpenalty=1000\n  \\justifying\n}{\\par\\endgroup}"

      assert tex =~ ~S(\begin{cvheader})
      assert tex =~ ~S(\end{cvheader})
      # Contact/header lines carry the penalties; URLs and entry descriptions
      # stay ragged-right and never enter the justifying environment.
      assert tex =~ ~S(\hyphenpenalty=1000)
      assert tex =~ ~S(\exhyphenpenalty=1000)
      refute tex =~ "\\justifying\n\\url"
    end

    test "renders clickable mailto and tel contact links" do
      tex =
        Latex.render(
          cv(%{
            email: "erika@example.com",
            phone: "+49 (30) 123456",
            profile_url: "https://example.com/erika"
          })
        )

      assert tex =~ ~S(\href{mailto:erika@example.com}{erika@example.com})
      assert tex =~ ~S|\href{tel:+4930123456}{+49 (30) 123456}|
      assert tex =~ ~S(\url{https://example.com/erika})
    end

    test "keeps the entry lead with its first subitem" do
      sections = [
        %{
          heading: "Experience",
          entries: [
            %{role: "Engineer", period: nil, description: "- Built things\n- Fixed things"}
          ]
        }
      ]

      tex = Latex.render(cv(%{sections: sections}))

      assert tex =~
               "\\textbf{Engineer}\\par\n\\nopagebreak\n\\begin{itemize}"

      assert tex =~ "\\item Built things"
    end

    test "renders a faculty as a muted line kept with the entry lead" do
      sections = [
        %{
          heading: "Education",
          entries: [
            %{
              role: "BSc, Informatik",
              period: "2014 - 2018",
              faculty: "Faculty 0",
              description: nil
            }
          ]
        }
      ]

      tex = Latex.render(cv(%{sections: sections}))

      assert tex =~
               "\\textbf{BSc, Informatik}" <>
                 "\\nobreak\\hfill\\mbox{\\small 2014 \\textendash{} 2018}\\par\n\\nopagebreak\n" <>
                 "{\\small\\color{cvmuted} Faculty 0}\\par"
    end

    test "shows the city line from the CV data" do
      tex = Latex.render(cv(%{address_lines: ["Berlin"]}))

      assert tex =~ ~S({\small Berlin})
      refute tex =~ "Muster"
    end

    test "uses textcomp for the explicit symbol commands" do
      assert Latex.render(cv()) =~ ~S(\usepackage{textcomp})
    end
  end
end
