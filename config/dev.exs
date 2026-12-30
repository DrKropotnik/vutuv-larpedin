import Config

# No nginx locally: serve uploaded avatars/screenshots from the project dir.
config :vutuv, :serve_uploads_locally, true

# AI image moderation is off in development: new uploads are approved
# immediately, and the image-scan worker auto-approves anything left in the
# moderation queue from before this setting on boot. Keep the Ollama URLs for
# the other AI features that still use them in dev (link-preview page check,
# translations, tag merge assist).
config :vutuv, :moderate_images, false
config :vutuv, :ollama_url, "http://10.28.0.3:11434,http://localhost:11434"

# Relax the dev Content-Security-Policy to allow `'unsafe-eval'` for scripts so
# Tidewave's `browser_eval` tool (which runs page JS via eval, e.g. to measure
# layout and confirm a change isn't clipped) is not blocked. DEV ONLY — the flag
# is read with compile_env and is never set in prod/test. Remove this line (or
# set it to false) to drop `'unsafe-eval'` from `script-src`; the pinned CV
# contact-reassembly hash stays in place. See the long note in
# VutuvWeb.Plug.ContentSecurityPolicy.
#
# It carries the Tidewave toolbar too when opted in (`TIDEWAVE_TOOLBAR=true`):
# Tidewave rewrites the existing `script-src` directive, which is always
# emitted now (for the pinned CV contact script).
config :vutuv, csp: [allow_eval: true]

# Tidewave's toolbar (injected into every dev HTML page, see the Tidewave plug
# in VutuvWeb.Endpoint) lets you point at an element in the running app and hand
# the agent the HEEx that rendered it. That mapping only exists if LiveView
# annotates its output: `debug_heex_annotations` wraps each component render in
# HTML comments naming its file and line, `debug_attributes` stamps the same
# origin onto the elements themselves. Phoenix 1.8 generates both for new apps;
# vutuv predates that, so they are set here. DEV ONLY — both add markup that has
# no business in a production page, and neither config/prod.exs nor
# config/test.exs sets them.
config :phoenix_live_view,
  debug_heex_annotations: true,
  debug_attributes: true

# Several sessions work this repository in parallel git worktrees, each with its
# own dev server against the same Postgres. Each gets its own database and its
# own port, derived from the checkout it runs in, so one session's `ecto.migrate`
# or `ecto.reset` does not land in every other tree and two servers do not race
# for 4000. The main checkout is unchanged: `vutuv1_dev` on 4000. `DEV_DATABASE`
# and `PORT` still win. See `Vutuv.MixProject.worktree_name/1`.
dev_database = System.get_env("DEV_DATABASE") || "vutuv1_dev#{Vutuv.MixProject.worktree_suffix()}"

dev_port =
  case System.get_env("PORT") do
    nil -> Vutuv.MixProject.worktree_port()
    port -> String.to_integer(port)
  end

# Public URLs, allowed websocket origins and generated links use the public
# HTTPS host, not the local listen address. This installation's canonical
# address is vutuv.xdvd.hackclub.app; the same app is also reachable at
# vutuv.eepy.page, and requests on either host render links/metadata for the
# host they arrived on (see VutuvWeb.PublicHost). The usual PHX_* variables
# still override the defaults.
dev_public_scheme = System.get_env("PHX_SCHEME") || "https"
dev_public_host = System.get_env("PHX_HOST") || "vutuv.xdvd.hackclub.app"

# The site themes' pinned domains (todo #13). `Vutuv.SiteThemes` is the source
# of truth for which hosts a theme answers on; mirrored here so the LiveView
# socket origin check (`check_origin`) and Tidewave's origin allowlist accept
# them too — without this, a LiveView on `larp.edin.eepy.page` is refused with
# "Could not check origin for Phoenix.Socket transport".
theme_hosts = ["larp.edin.eepy.page", "larped.inoa.cl", "lock.edin.eepy.page", "locked.inoa.cl"]

dev_public_hosts =
  ([dev_public_host, "vutuv.xdvd.hackclub.app", "vutuv.eepy.page"] ++
     theme_hosts ++
     String.split(System.get_env("PUBLIC_HOSTS") || "", ",", trim: true))
  |> Enum.map(fn host -> host |> String.trim() |> String.downcase() end)
  |> Enum.reject(&(&1 == ""))
  |> Enum.uniq()

dev_public_port =
  case System.get_env("PHX_URL_PORT") do
    nil -> if dev_public_scheme == "https", do: 443, else: 80
    port -> String.to_integer(port)
  end

dev_public_authority =
  if dev_public_port in [80, 443],
    do: dev_public_host,
    else: "#{dev_public_host}:#{dev_public_port}"

dev_allowed_origins =
  ([
     "#{dev_public_scheme}://#{dev_public_authority}",
     "#{dev_public_scheme}://www.#{dev_public_authority}"
   ] ++
     Enum.map(dev_public_hosts, fn host ->
       authority = if dev_public_port in [80, 443], do: host, else: "#{host}:#{dev_public_port}"
       "#{dev_public_scheme}://#{authority}"
     end) ++
     ["http://localhost:#{dev_port}", "http://127.0.0.1:#{dev_port}"] ++
     String.split(System.get_env("CHECK_ORIGINS") || "", ",", trim: true))
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))
  |> Enum.uniq()

config :vutuv, :public_hosts, dev_public_hosts

# Tidewave's toolbar injects a floating button into every dev HTML page. On a
# publicly reachable dev server that button is visible to every visitor, so it
# is hidden by default; set TIDEWAVE_TOOLBAR=true to opt in (only logged-in
# admins and loopback requests see it, see VutuvWeb.Plug.TidewaveDev).
# Tidewave itself stays usable from the web UI at /tidewave for an admin logged
# into either public host; its WebSocket/upload origin check must allow both
# hosts plus localhost.
dev_tidewave_toolbar =
  case System.get_env("TIDEWAVE_TOOLBAR", "false") |> String.trim() |> String.downcase() do
    value when value in ~w(1 true yes on) -> true
    _ -> false
  end

config :vutuv,
  tidewave_toolbar: dev_tidewave_toolbar,
  tidewave_allowed_origins:
    Enum.map(dev_public_hosts, &"//#{&1}") ++
      ["//localhost:#{dev_port}", "//127.0.0.1:#{dev_port}"]

config :vutuv, VutuvWeb.Endpoint,
  # Bind the IPv6 wildcard (`::`). On Linux with bindv6only=0 this is
  # dual-stack, so both IPv4 and IPv6 (needed for Hack Club Nest's IPv6
  # reverse proxy) are served on the same port.
  http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}, port: dev_port],
  url: [host: dev_public_host, port: dev_public_port, scheme: dev_public_scheme],
  # Dev-only signing secret so `mix phx.server` boots without extra setup.
  # This is not a real secret: it only signs localhost dev sessions/cookies.
  # Production reads its secret_key_base from the environment in runtime.exs,
  # and the test env has its own in config/test.exs.
  secret_key_base: "ijWzKCx7VABaOUeORdkVKPKRD3oDmIkgeynooZRJ64AvDyMpbY3dAPZmU2LlegOv",
  debug_errors: true,
  code_reloader: true,
  check_origin: dev_allowed_origins,
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:vutuv, ~w(--sourcemap=inline --watch)]},
    # The Milkdown editor is its own entry point (see the esbuild block in
    # config/config.exs), so it needs its own watcher — without it an edit to
    # markdown_editor.js rebuilds nothing and the browser keeps serving the
    # bundle from whenever `mix assets.build` last ran.
    esbuild_markdown_editor:
      {Esbuild, :install_and_run, [:markdown_editor, ~w(--sourcemap=inline --watch)]},
    # Not `tailwind --watch`: the v4 CLI's watch mode rebuilds from a cached
    # copy of @import'ed CSS and ignores CSS edits outright, so changes to
    # components.css silently never reached the browser. The replacement runs
    # a correct one-shot build per change — see VutuvWeb.TailwindWatcher.
    tailwind: {VutuvWeb.TailwindWatcher, :watch, [:vutuv]}
  ],
  public_url: "#{dev_public_scheme}://#{dev_public_authority}/",
  live_reload: [
    patterns: [
      ~r{priv/static/(?!assets).*\.(js|css|png|jpeg|jpg|gif|svg)$},
      ~r{priv/static/assets/.*(js|css)$},
      ~r{priv/gettext/.*(po)$},
      ~r{lib/vutuv_web/views/.*(ex)$},
      ~r{lib/vutuv_web/templates/.*(eex|heex)$}
    ]
  ]

config :logger, :console, format: "[$level] $message\n"

config :phoenix, :stacktrace_depth, 20

config :vutuv, Vutuv.Repo,
  adapter: Ecto.Adapters.Postgres,
  username: "postgres",
  password: "postgres",
  database: dev_database,
  hostname: "localhost",
  pool_size: 10,
  # Keep the dev log readable: don't echo every SQL query.
  log: false

# Send through a real SMTP relay when SMTP_RELAY is set (same variables as
# config/runtime.exs); otherwise keep the local mailbox preview in development.
if smtp_relay = System.get_env("SMTP_RELAY") do
  smtp_tls =
    case System.get_env("SMTP_TLS", "never") do
      "always" -> :always
      "if_available" -> :if_available
      _never -> :never
    end

  config :vutuv, Vutuv.Mailer,
    adapter: Vutuv.Mailer.SMTP,
    relay: smtp_relay,
    port: String.to_integer(System.get_env("SMTP_PORT") || "587"),
    username: System.get_env("SMTP_USERNAME") || "",
    password: System.get_env("SMTP_PASSWORD") || "",
    tls: smtp_tls,
    ssl: System.get_env("SMTP_SSL") == "true",
    retries: 3

  config :vutuv, :dev_mailbox, false
else
  config :vutuv, Vutuv.Mailer, adapter: Swoosh.Adapters.Local

  # Show a link to the dev mailbox (/sent_emails, routed only in dev) on the
  # login pages so PINs are one click away while developing. The mailbox is
  # the persistent archive (Vutuv.Notifications.DevMailbox), not Swoosh's
  # in-memory preview, so captured mail survives a restart.
  config :vutuv, :dev_mailbox, true
end

# Exercise the bounce webhook locally:
#   curl -X POST -H "Authorization: Bearer dev-bounce-webhook-token" \
#     -H "Content-Type: message/rfc822" --data-binary @dsn.eml \
#     http://localhost:4000/webhooks/bounces
config :vutuv, :bounce_webhook_token, "dev-bounce-webhook-token"

# No Postfix mail log to tail in dev; the log watcher stays off (it would also
# start with no configured path and just :ignore). Test bounce handling via the
# webhook above, or the Deliverability context directly.
config :vutuv, :bounce_watcher, false

# CV PDF signing (Vutuv.PdfSign), see docs/DEVELOPERS.md. Generate the local
# key pair with scripts/pdf_signing/generate_cert.sh; missing files fail open
# to unsigned PDFs.
pdf_signing_dir = Path.expand("../shared/pdf_signing", __DIR__)

config :vutuv, Vutuv.PdfSign,
  key_path:
    System.get_env("VUTUV_PDF_SIGNING_KEY_PATH") ||
      Path.join(pdf_signing_dir, "vutuv-pdf-signing.key"),
  cert_path:
    System.get_env("VUTUV_PDF_SIGNING_CERT_PATH") ||
      Path.join(pdf_signing_dir, "vutuv-pdf-signing.pem"),
  openssl: System.get_env("OPENSSL_PATH") || "openssl"
