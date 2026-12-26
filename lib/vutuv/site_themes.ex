defmodule Vutuv.SiteThemes do
  @moduledoc """
  The installation's site themes: the brand and palette a member sees while
  reading vutuv.

  `Vutuv.Prefs` owns the choice (the installation default at
  `/admin/preferences`, a member's own override at `/settings/preferences`);
  this module owns what each choice **means** — its public name and tagline,
  the pinned domains it may be served from, its brand logo, and the few
  behavioural flags renderers ask about (LarpedIn's larp easter eggs,
  LockedIn's forced-dark palette).

  A theme is a plain map with `:id`, `:name`, `:tagline`, `:hosts`,
  `:owner_name`, `:owner_url`, `:lie_easter_eggs?` and `:dark?` keys. It is
  deliberately not a struct: the registry is a compile-time constant read from
  module attributes, and Elixir does not allow a module's own struct in those
  attributes.

  The themes are a closed registry. A host that names one of the pinned domains
  selects that theme for the request, so the domain and the branding can never
  disagree; on any other host the signed-in member's own choice wins, falling
  back to the installation default.
  """

  alias Vutuv.Prefs

  @vutuv_logo_svg ~S|<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" role="img" aria-label="vutuv">
  <defs>
    <linearGradient id="vutuvSiteThemeIcon" x1="0" y1="0" x2="512" y2="512" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#1e40af"/>
      <stop offset="1" stop-color="#2563eb"/>
    </linearGradient>
  </defs>
  <rect width="512" height="512" rx="118" fill="url(#vutuvSiteThemeIcon)"/>
  <g fill="#ffffff" transform="translate(-444.223 -1633.924) scale(4.330425)">
    <path d="M154.3,468c-4.1-8-8.3-17.4-12.5-28.1c-4.2-10.7-8.2-22.4-12-35h19c0.8,3.1,1.7,6.5,2.8,10.1c1.1,3.6,2.2,7.3,3.4,11 c1.2,3.7,2.3,7.3,3.5,10.9c1.2,3.5,2.3,6.7,3.4,9.6c1-2.9,2.2-6.1,3.4-9.6c1.2-3.5,2.4-7.1,3.6-10.9c1.2-3.7,2.3-7.4,3.4-11 c1.1-3.6,2-7,2.8-10.1h18.5c-3.8,12.6-7.8,24.3-12,35c-4.2,10.7-8.4,20.1-12.5,28.1H154.3z"/>
  </g>
</svg>|

  @themes [
    %{
      id: "vutuv",
      name: "vutuv",
      tagline: "The friendly social/business network",
      hosts: [],
      owner_name: nil,
      owner_url: nil,
      lie_easter_eggs?: false,
      dark?: false
    },
    %{
      id: "larpedin",
      name: "LarpedIn",
      tagline: "The LinkedIn for Larpers",
      hosts: ["larp.edin.eepy.page", "larped.inoa.cl"],
      owner_name: "LarpedIn",
      owner_url: "https://larp.edin.eepy.page",
      lie_easter_eggs?: true,
      dark?: false
    },
    %{
      id: "lockedin",
      name: "LockedIn",
      tagline: "The dark LinkedIn for Larpers",
      hosts: ["lock.edin.eepy.page", "locked.inoa.cl"],
      owner_name: "LockedIn",
      owner_url: "https://lock.edin.eepy.page",
      lie_easter_eggs?: false,
      dark?: true
    }
  ]

  @by_id Map.new(@themes, &{&1.id, &1})
  @default Map.fetch!(@by_id, "vutuv")

  @doc "Every theme, in selector order."
  def all, do: @themes

  @doc "The theme ids a member or administrator may choose."
  def ids, do: Enum.map(@themes, & &1.id)

  @doc "The theme with `id`, or the vutuv default for an unknown or missing id."
  def fetch(id) when is_binary(id), do: Map.get(@by_id, id, @default)
  def fetch(_id), do: @default

  @doc "The shipped default theme."
  def default, do: @default

  @doc """
  The name this theme is shown as. The vutuv theme takes the installation's
  configured `:node_name` (an intranet may call itself anything); LarpedIn and
  LockedIn keep their brand names whatever the installation is called.
  """
  def name(%{id: "vutuv"}), do: Vutuv.SiteName.get()
  def name(%{name: name}), do: name

  @doc """
  The theme a member sees: their own `Vutuv.Prefs` choice, or the installation
  default when they have not chosen (and for a logged-out visitor).
  """
  def for_user(nil), do: Prefs.default(:site_theme) |> fetch()

  def for_user(user) do
    user
    |> Prefs.get(:site_theme)
    |> fetch()
  end

  @doc """
  The theme for one request. A pinned theme domain wins over every personal
  choice, so `larp.edin.eepy.page` is always LarpedIn and
  `lock.edin.eepy.page` always LockedIn; any other host uses `user`'s choice.
  """
  def for_request(user, host) do
    case for_host(host) do
      nil -> for_user(user)
      theme -> theme
    end
  end

  @doc "The theme pinned to `host`, or nil when the host belongs to no theme."
  def for_host(host) when is_binary(host) do
    host = normalize(host)

    Enum.find(@themes, fn theme -> host in theme.hosts end)
  end

  def for_host(_host), do: nil

  @doc "Every domain a theme may be served from, across all themes."
  def hosts, do: Enum.flat_map(@themes, & &1.hosts)

  @doc """
  The first pinned domain of `theme`, or nil for the default theme (which lives
  on the installation's canonical host). Renderers use this to advertise the
  address a themed profile belongs to.
  """
  def domain(%{hosts: [host | _]}), do: host
  def domain(%{}), do: nil

  @doc "The absolute origin of a theme's pinned domain, or nil for vutuv."
  def origin(theme) do
    case domain(theme) do
      nil -> nil
      host -> "https://" <> host
    end
  end

  @doc "The brand logo for `theme`, as a safe static SVG fragment."
  def logo_svg(%{id: "larpedin"}), do: linkedin_logo("#0A66C2", "LarpedIn")
  def logo_svg(%{id: "lockedin"}), do: linkedin_logo("#70B5F9", "LockedIn")
  def logo_svg(%{}), do: @vutuv_logo_svg

  def logo_svg(id), do: id |> fetch() |> logo_svg()

  # LarpedIn wears LinkedIn's own blue; LockedIn the lighter blue LinkedIn uses
  # in its dark mode, so the mark stays legible on the dark palette. The inline
  # lockup carries the wordmark in the same blue next to the rounded box with a
  # white "in" knocked into it, replacing the standalone icon; the accessible
  # name stays the full brand name. Private-instance imitation; the LinkedIn
  # mark is a registered trademark.
  defp linkedin_logo(fill, label) do
    word = String.trim_trailing(label, "In")

    # The boxed "in" sits directly against the wordmark, as in LinkedIn's
    # lockup. LinkedIn Sans is proprietary; the stack names it first and falls
    # back to metrically close geometric/humanist sans faces.
    ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 94 24" width="94" height="24" ) <>
      ~s(role="img" aria-label="#{label}">) <>
      ~s(<text x="0" y="19" fill="#{fill}" ) <>
      ~s(font-family="'LinkedIn Sans', 'Helvetica Neue', Helvetica, Arial, sans-serif" ) <>
      ~s(font-size="20" font-weight="700" letter-spacing="-0.6" textLength="66" ) <>
      ~s(lengthAdjust="spacingAndGlyphs">#{word}</text>) <>
      ~s(<rect x="70" y="0" width="24" height="24" rx="4" fill="#{fill}"/>) <>
      ~s(<text x="82" y="17" fill="#ffffff" text-anchor="middle" ) <>
      ~s(font-family="'LinkedIn Sans', 'Helvetica Neue', Helvetica, Arial, sans-serif" ) <>
      ~s(font-size="15" font-weight="700">in</text>) <>
      ~s(</svg>)
  end

  @doc "Whether the theme advertises the larp mark and adds its hover easter eggs."
  def lie_easter_eggs?(%{lie_easter_eggs?: value}), do: value

  @doc "Whether the theme forces the dark palette (LockedIn)."
  def dark?(%{dark?: value}), do: value

  defp normalize(host) do
    host
    |> to_string()
    |> String.trim()
    |> String.downcase()
    |> String.trim_trailing(".")
  end
end
