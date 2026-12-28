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
    test "sets the PDF metadata through hyperref with escaped values" do
      tex =
        Latex.render(
          cv(%{
            headline: "Engineer & *builder*",
            skills: [%{name: "Elixir"}, %{name: "R&D"}]
          })
        )

      assert tex =~ ~S(\hypersetup{)
      assert tex =~ ~S(pdftitle={CV: Erika Beispiel})
      assert tex =~ ~S(pdfauthor={Erika Beispiel})
      assert tex =~ ~S(pdfsubject={Engineer \& builder})
      assert tex =~ ~S(pdfkeywords={Elixir, R\&D})
      assert tex =~ ~S(pdfcreator={vutuv})
    end

    test "uses real sections styled with titlesec and hyperref bookmarks" do
      tex = Latex.render(cv())

      assert tex =~ ~S(\usepackage{titlesec})
      assert tex =~ ~S(\usepackage[hidelinks]{hyperref})
      assert tex =~ ~S(\setcounter{secnumdepth}{0})

      assert tex =~
               ~S(\titleformat{\section}{\Large\bfseries}{}{0pt}{}[\vspace{1pt}\titlerule])

      assert tex =~ ~S(\titlespacing*{\section}{0pt}{10pt}{6pt})
      assert tex =~ "\\section{Experience}"
    end

    test "registers each entry as a level-2 PDF outline bookmark under its section" do
      tex = Latex.render(cv())

      # hyperref owns the section (level-1) outline entry; every entry adds a
      # level-2 \pdfbookmark with a unique per-section destination key, so the
      # PDF outline nests section → entry instead of being one flat page.
      assert tex =~ ~S(\pdfbookmark[2]{Engineer}{cvsec.1.entry.1})
      refute tex =~ "\\cvsection"
      refute tex =~ "\\cventry"
      refute tex =~ "\\newcounter"
    end

    test "wraps each entry in samepage so it never splits across a page" do
      tex = Latex.render(cv())

      # The \nopagebreaks alone cannot guard the itemize topsep glue; {\samepage}
      # raises the list/item penalties to boot.
      assert tex =~ "{\\samepage\n\\pdfbookmark[2]{Engineer}"
    end

    test "sets the entry title line justified and hyphenation-free" do
      tex = Latex.render(cv())

      assert tex =~
               ~S({\hyphenpenalty=10000\exhyphenpenalty=10000 \justifying \textbf{Engineer}\nobreak\hfill\mbox{\small 2020 \textendash{} 2021}\par})
    end

    test "section headings keep escaped text and are never uppercased" do
      sections = [%{heading: "Certificates & Licenses", entries: []}]
      tex = Latex.render(cv(%{sections: sections}))

      assert tex =~ ~S(\section{Certificates \& Licenses})
      # The user's hard rule (todo #14): never \MakeUppercase section headings.
      refute tex =~ "MakeUppercase"
      assert tex =~ ~S(\titleformat{\section}{\Large\bfseries})
    end

    test "is ragged-right globally, justifying the masthead and entry title lines" do
      tex = Latex.render(cv())

      assert tex =~ ~S(\usepackage{ragged2e})
      assert tex =~ ~S(\raggedright)

      assert tex =~
               "\\newenvironment{cvheader}{%\n  \\par\\begingroup\n  \\hyphenpenalty=1000\n  \\exhyphenpenalty=1000\n  \\justifying\n}{\\par\\endgroup}"

      assert tex =~ ~S(\begin{cvheader})
      assert tex =~ ~S(\end{cvheader})
      # The sections that avoid hyphen-breaking are the justified ones: the
      # masthead carries the 1000 penalties, the entry title line the 10000
      # ones. URLs and entry descriptions stay ragged-right.
      assert tex =~ ~S(\hyphenpenalty=1000)
      assert tex =~ ~S(\exhyphenpenalty=1000)
      assert tex =~ ~S(\hyphenpenalty=10000\exhyphenpenalty=10000 \justifying \textbf{Engineer})
      refute tex =~ "\\justifying\n\\url"
    end

    test "centres the contact and address masthead lines at body size" do
      tex = Latex.render(cv(%{email: "erika@example.com", address_lines: ["Berlin"]}))

      # Batch-5 (git archaeology 7e9e6547..239fb64b): the email/phone/address
      # lines were body size before the fork's 4776bb79 shrank them — they
      # stay body size, no \small (the headline keeps its smaller size).
      assert tex =~ "{\\centering \\href{mailto:erika@example.com}"
      assert tex =~ ~S({\centering Berlin\par})
      refute tex =~ ~S({\centering\small \href)
      refute tex =~ ~S({\centering\small Berlin)
    end

    test "zeroes the ragged2e justified indent so later entries are not indented" do
      tex = Latex.render(cv())

      # ragged2e captures \JustifyingParindent at package-load time, before
      # the template's \setlength{\parindent}{0pt}; every \justifying then
      # re-applied the class default (~16.94pt) to the entry role lines —
      # the "entries after the first are indented" bug (batch-5 finding A).
      assert tex =~ ~S(\usepackage{ragged2e})
      assert tex =~ ~S(\setlength{\JustifyingParindent}{0pt})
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

      # The whole entry (title + list) is one {\samepage} block, so the title
      # can never be left behind on the previous page.
      assert tex =~ "{\\samepage"
      assert tex =~ "\\begin{itemize}"
      assert tex =~ "\\item Built things"
    end

    test "renders the faculty as a bold line matching the entry title" do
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

      # Bold like the role title (batch-5 instruction), on its own line
      # under it — no muted colour.
      assert tex =~ "\\nopagebreak\n\\textbf{Faculty 0}\\par"
      refute tex =~ "cvmuted"
    end

    test "puts the organization below the title when workplace-below-title is set" do
      sections = [
        %{
          heading: "Experience",
          entries: [
            %{
              role: "Engineer",
              organization: "Acme",
              workplace_below_title?: true,
              period: nil,
              description: nil
            }
          ]
        }
      ]

      tex = Latex.render(cv(%{sections: sections}))

      assert tex =~ "\\textbf{Engineer}"
      assert tex =~ "\\nopagebreak\n\\textbf{Acme}\\par"
    end

    test "concise modes keep the plain item description" do
      entry = %{
        title: "Chess",
        organization: "Club",
        description: "Meets **weekly**"
      }

      for {mode, label} <- [
            {"comma", "Chess, Club, Meets weekly"},
            {"inline", "Chess, Club (Meets weekly)"},
            {"bullets", "Chess, Club (Meets weekly)"}
          ] do
        sections = [%{heading: "Interests", listing_mode: mode, entries: [entry]}]
        tex = Latex.render(cv(%{sections: sections}))
        assert tex =~ label, mode
      end
    end

    test "shows the city line from the CV data" do
      tex = Latex.render(cv(%{address_lines: ["Berlin"]}))

      assert tex =~ ~S({\centering Berlin\par})
      refute tex =~ "Muster"
    end

    test "uses textcomp for the explicit symbol commands" do
      assert Latex.render(cv()) =~ ~S(\usepackage{textcomp})
    end
  end
end
