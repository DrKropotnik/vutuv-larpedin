defmodule VutuvWeb.CV.TemplateTest do
  use ExUnit.Case, async: true

  alias VutuvWeb.CV.Template

  defp cv do
    %{
      name: "Ada <Lovelace>",
      headline: "Analytical **engineer**",
      email: "ada@example.com",
      phone: "+49 (30) 123456",
      profile_url: "https://example.com/ada",
      username: "ada",
      birthdate: "1815-12-10",
      address_lines: ["Analytical Way 1", "London"],
      work_groups: [
        {"employment",
         [
           %{
             title: "Engineer",
             organization: "Acme",
             description: "Built engines",
             start: "1840",
             end: nil
           }
         ]}
      ],
      educations: [
        %{
          kind: "university",
          school: "UoL",
          degree: "None",
          field_of_study: nil,
          description: nil,
          start: "1830",
          end: "1835"
        }
      ],
      skills: [%{name: "Maths"}, %{name: "Code"}],
      qualifications: [],
      languages: [%{name: "English", fluency: "Native"}],
      publications: [],
      links: [%{label: "Blog", url: "https://blog.example"}],
      social_media: [%{network: "Mastodon", handle: "@ada", url: "https://mastodon.example/@ada"}],
      sections: [
        %{
          key: "employment",
          heading: "Experience",
          entries: [
            %{
              id: "w1",
              title: "Engineer",
              organization: "Acme",
              role: "Engineer, Acme",
              period: "1840",
              description: "Built engines"
            }
          ]
        }
      ],
      lie: :strip
    }
  end

  test "variables are substituted and HTML-escaped in :html mode" do
    out = Template.render(cv(), "<p>{{name}} — {{email}}</p>", :html)
    assert out =~ "<p>Ada &lt;Lovelace&gt; — ada@example.com</p>"
  end

  test "variables are LaTeX-escaped in :latex mode" do
    cv = %{cv() | name: "100% _x_ $y"}
    out = Template.render(cv, "{{name}}", :latex)
    assert out == "100\\% \\_x\\_ \\$y"
  end

  test "the template's own literal markup passes through untouched" do
    out = Template.render(cv(), "<b>{{name}}</b>", :html)
    assert out == "<b>Ada &lt;Lovelace&gt;</b>"
  end

  test "loops iterate over the CV lists" do
    out = Template.render(cv(), "{{#skills}}{{name}}; {{/skills}}", :html)
    assert out == "Maths; Code; "
  end

  test "the section/entry pair nests" do
    out =
      Template.render(
        cv(),
        "{{#sections}}{{heading}}: {{#entries}}{{title}}{{/entries}}{{/sections}}",
        :html
      )

    assert out == "Experience: Engineer"
  end

  test "work loop exposes parsed fields" do
    out =
      Template.render(cv(), "{{#work}}{{title}} @ {{organization}} ({{start}}){{/work}}", :html)

    assert out == "Engineer @ Acme (1840)"
  end

  test "unknown variables and loops render as nothing" do
    assert Template.render(cv(), "a{{nope}}b{{#nope}}x{{/nope}}c", :html) == "abc"
  end

  test "an unclosed loop is an error" do
    assert_raise ArgumentError, fn -> Template.render(cv(), "{{#skills}}x", :html) end
  end

  test "a markdown description is flattened to plain text" do
    out =
      Template.render(
        cv(),
        "{{#sections}}{{#entries}}{{description}}{{/entries}}{{/sections}}",
        :html
      )

    assert out == "Built engines"
  end
end
