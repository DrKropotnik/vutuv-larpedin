defmodule Vutuv.CvVisibility do
  @moduledoc """
  Per-item CV visibility and anti-scrape display modes for contact details
  (email addresses and phone numbers).

  Each contact item carries two independent four-value settings —
  `cv_member_display` for signed-in members and `cv_anonymous_display` for
  logged-out visitors — each one of:

    * `hidden` — not shown to that audience at all;
    * `normal` — shown in the clear;
    * `encoded` — shown HTML-entity-obfuscated: every character is written as a
      decimal character reference, so the page still reads, selects and clicks
      as a normal address while the HTML source holds no plaintext for a naive
      harvester to regex. No JavaScript required.
    * `javascript` — the plaintext never appears in the HTML at all: it is
      stored as character codes and reassembled into the element (and its
      `mailto:`/`tel:` link) by a tiny inline script on load. Stronger against
      source scrapers than `encoded`, but needs JavaScript on the viewer.

  `auto_hide?` is the universal "is this in the CV at all" flag every CV item
  carries. For contact items it is kept in lockstep with the member setting —
  `auto_hide? == (cv_member_display == "hidden")` — so the builder's single
  show/hide checkbox and the member display mode can never disagree. The
  anonymous setting is independent and never touches `auto_hide?`.

  Only the CV renders use these modes; the public profile keeps showing the
  real address (gated by `public?`), so anti-scrape obfuscation never changes
  what a member's own profile page looks like.
  """

  import Ecto.Changeset, only: [cast: 3, validate_inclusion: 3, get_field: 2, put_change: 3]

  @displays ~w(hidden normal encoded javascript)

  @doc "The four display modes, in the order the settings UI lists them."
  def displays, do: @displays

  @doc "Human labels for the settings UI, keyed by mode."
  def display_labels do
    %{
      "hidden" => "Hidden",
      "normal" => "Normal",
      "encoded" => "Encoded (anti-scrape)",
      "javascript" => "JavaScript (anti-scrape)"
    }
  end

  @doc """
  `{label, value}` pairs for a settings `<select>`, in `displays/0` order.
  Shared by the email and phone-number CV-settings forms so both offer the
  same four modes in the same order.
  """
  def display_options do
    labels = display_labels()
    Enum.map(@displays, fn mode -> {labels[mode], mode} end)
  end

  @doc """
  Cast the three CV-visibility fields onto a changeset, validate the two display
  enums, and keep `auto_hide?` in sync with `cv_member_display`.

  Whichever side the caller changed, the other follows: setting the member
  display decides hidden-ness; toggling the builder checkbox drives the member
  display to `hidden`/`normal`, keeping any visible mode already chosen.
  """
  def cast_cv_fields(changeset, attrs) do
    changeset
    |> cast(attrs, [:auto_hide?, :cv_member_display, :cv_anonymous_display])
    |> validate_inclusion(:cv_member_display, @displays)
    |> validate_inclusion(:cv_anonymous_display, @displays)
    |> sync_auto_hide()
  end

  # Detects a change by key presence in `changeset.changes` rather than by the
  # changed *value*, because `auto_hide?` can legitimately change to `false` and
  # a truthiness check would miss that and skip the sync. The synced value is
  # written with `put_change/3`; when it already equals the stored value Ecto
  # records no change, which is correct — the effective value (read with
  # `get_field/2`) is the same either way.
  defp sync_auto_hide(changeset) do
    cond do
      Map.has_key?(changeset.changes, :cv_member_display) ->
        put_change(changeset, :auto_hide?, get_field(changeset, :cv_member_display) == "hidden")

      Map.has_key?(changeset.changes, :auto_hide?) ->
        hidden? = get_field(changeset, :auto_hide?)
        current = get_field(changeset, :cv_member_display)

        mode =
          cond do
            hidden? -> "hidden"
            current in @displays and current != "hidden" -> current
            true -> "normal"
          end

        put_change(changeset, :cv_member_display, mode)

      true ->
        changeset
    end
  end

  @doc "The display mode that applies for a viewer kind: `:member` or `:anonymous`."
  def display_for(%{cv_member_display: member}, :member), do: member
  def display_for(%{cv_anonymous_display: anon}, :anonymous), do: anon

  @doc "Whether a contact item is hidden for a viewer kind."
  def hidden_for?(item, viewer_kind), do: display_for(item, viewer_kind) == "hidden"

  @doc """
  The viewer kind for a CV render: `:member` when a user is signed in,
  `:anonymous` otherwise.
  """
  def viewer_kind(nil), do: :anonymous
  def viewer_kind(%{__struct__: _mod}), do: :member

  ## Anti-scrape rendering (pure functions of the value)

  @doc """
  HTML-entity-obfuscate a value for `encoded` mode: every character becomes a
  decimal character reference (`e` -> `&#101;`). Browsers decode these in both
  text nodes and attribute values, so the page still shows, selects and clicks
  as the plain value while the source holds no plaintext.
  """
  def encode_html(value) when is_binary(value) do
    value
    |> String.to_charlist()
    |> Enum.map_join(fn cp -> "&##{cp};" end)
  end

  @doc """
  The character-code list a `javascript`-mode fragment stores, so the plaintext
  never appears in the HTML source.
  """
  def char_codes(value) when is_binary(value) do
    value |> String.to_charlist() |> Enum.join(",")
  end

  # The exact inline script body. `ContentSecurityPolicy` pins its SHA-256 hash
  # in `script-src`, so the browser runs this one fixed script while refusing
  # every other inline script.
  @boot_script """
  (function(){
    var els=document.querySelectorAll('.cv-js-contact');
    for(var i=0;i<els.length;i++){
      var el=els[i];
      var codes=(el.getAttribute('data-codes')||'').split(',').filter(Boolean);
      var s='';
      for(var j=0;j<codes.length;j++){s+=String.fromCharCode(parseInt(codes[j],10));}
      el.textContent=s;
      var prefix=el.getAttribute('data-prefix');
      if(prefix!==null&&prefix!==''){
        var hrefCodes=(el.getAttribute('data-href-codes')||'').split(',').filter(Boolean);
        var hrefText='';
        for(var k=0;k<hrefCodes.length;k++){hrefText+=String.fromCharCode(parseInt(hrefCodes[k],10));}
        var a=document.createElement('a');
        a.href=prefix+(hrefCodes.length?hrefText:s);
        a.textContent=s;
        el.innerHTML='';
        el.appendChild(a);
      }
      el.classList.remove('cv-js-contact');
      el.classList.add('cv-js-done');
    }
  })();
  """

  @doc """
  The single inline `<script>` a `javascript`-mode CV carries (once, at the end
  of the document). It walks every `.cv-js-contact` element, reassembles its
  text and `href` from the `data-codes` character codes, and reveals it — so the
  plaintext lives only in the script's runtime memory, never in the source.
  """
  def javascript_boot_script, do: "<script>#{@boot_script}</script>"

  @doc "The CSP `sha256-…` source hash of `javascript_boot_script/0`'s body."
  def javascript_boot_script_hash do
    "sha256-" <> Base.encode64(:crypto.hash(:sha256, @boot_script))
  end
end
