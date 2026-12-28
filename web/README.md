# The site of Synesthia

One page about the app, one each for support and privacy, and one for addresses
that don't exist. Astro 7 (static output) + Tailwind v4, no client framework.

```sh
npm install
npm run dev      # http://localhost:4321
npm run build    # -> dist/
npm run preview
npm run check    # Prettier and `astro check`
npm run typecheck # the Functions
```

## Still placeholder

Everything pending lives in `src/consts.ts`:

| What                  | Where           | Current value                             | Consequence while it stands                                                                                                                          |
| --------------------- | --------------- | ----------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| Mac App Store listing | `APP_STORE_URL` | `https://apps.apple.com/app/id0000000000` | Nothing — `APP_STORE_AVAILABLE` is `false`, so no button points at it                                                                                |
| Twitter/X handle      | `SITE.social`   | `@synesthia_app`                          | `twitter:site` / `twitter:creator` are **omitted**, on purpose: attributing the card to a handle that doesn't exist is worse than not attributing it |

Settled, but worth knowing where they live: `site` in `astro.config.mjs` (feeds
canonical URLs, Open Graph, the JSON-LD graph and the sitemap), the `Sitemap:`
line in `public/robots.txt`, `RELEASE` in `src/consts.ts` (the version and what it
needs, shown next to the download), and `CONTACT` there, which is a personal address
because synesthia.app has no mail.

## Analytics

Google Analytics 4, measurement ID in `GA_MEASUREMENT_ID` (`src/consts.ts`),
overridable per environment with `PUBLIC_GA_ID`. To build with none of it —
no script, no cookie, no listeners — give it anything that isn't a real ID:

```sh
PUBLIC_GA_ID=off npm run build
```

Do that for a build that is only looked at or tested on your own Mac. Any other
one counts those visits with everybody else's.

Two files:

- **`src/components/Analytics.astro`** bootstraps the tag, and is where the
  opt-out lives. It checks Do Not Track and Global Privacy Control _before_
  injecting the script, so an opted-out visitor causes no request at all, and
  sets `<html data-analytics="on">` only if it really loaded.
- **`src/scripts/analytics.ts`** is the behavioural half, loaded by the layout on
  every page (including the legal ones — outbound and `mailto:` clicks happen
  there too). It reads that flag and attaches nothing without it.

Beyond the automatic `page_view`, these custom events are sent:

| Event               | Parameters                                            | Answers                                    |
| ------------------- | ----------------------------------------------------- | ------------------------------------------ |
| `download_click`    | `channel`, `placement`, `release_version`, `link_url` | Did anyone download, and from which button |
| `outbound_click`    | `link_url`, `link_domain`, `link_text`, `placement`   | Where the page sends people                |
| `contact_click`     | `address`, `placement`                                | Whether the support address gets used      |
| `nav_click`         | `target`, `placement`                                 | Which section people go looking for        |
| `section_view`      | `section`                                             | Which sections actually got seen           |
| `scroll_depth`      | `percent` (25/50/75/90)                               | How far down the pitch gets read           |
| `select_visualizer` | `visualizer`, `method` (`wall`, `button`, `keyboard`) | Which visualizers people open              |
| `film`              | `action` (`play`, `pause`, `sound_on`, `sound_off`)   | Whether people want its sound              |
| `web_vitals`        | `metric_name`, `metric_value`, `metric_rating`        | LCP / CLS / INP from real visitors         |

`download_click` covers both channels rather than using GA4's automatic
`file_download`, which fires for neither: the App Store button is outbound and
`/download` is an extensionless redirect. `web_vitals` sends CLS multiplied by
1000 so it stays a useful integer — divide it back when reading.

`placement` comes from `data-placement`, which `DownloadOptions` threads through
to each button (`header`, `hero`, `cta`). The two links to the last version for
older Macs have `older` and `support`, and say which version that is in
`data-release`, or it would be counted as the current one. Every other link falls
back to which landmark it sits in.

The privacy page enumerates all of this, and promises the DNT behaviour. If you
add an event, add it there too.

## Headers

`public/_headers` is Cloudflare Pages' header config, copied into `dist/` by the
build. It sets a CSP whose real job is the host allowlist (`unsafe-inline` is
unavoidable for scripts on a static host — the JSON-LD and the analytics
bootstrap are both inline), the usual `nosniff` / `Referrer-Policy` /
`Permissions-Policy` set, and `immutable` caching for `/_astro/*`, which Pages
otherwise revalidates on every visit.

Check it after changing anything that loads from a third-party host, since a
blocked request is silent in production. Locally:

```sh
npm run build && npm run pages-dev   # then look at the response headers
```

## How the page works

What somebody who has never heard of Synesthia has to see first is that it draws
music, and that it knows where the music is going. So the page opens with a film
and the timeline under it, and everything else comes after that.

| Part                       | What it is                                                                                                                                                                              |
| -------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Film.astro` + `film.ts`   | 27 seconds of the Demo Track, in silence until somebody presses "Play with sound". The timeline under it has the song's own Sections and Drops from its Song Map, and is there to click |
| `Score.astro`              | The same moments of the song, in several visualizers                                                                                                                                    |
| `Wall.astro` + `wall.ts`   | Every visualizer. One plays while somebody points at it, and on a phone while it is large and in the middle of the screen                                                               |
| `Viewer.astro` + `wall.ts` | …and the same ones large, in a `<dialog>`, with arrow keys                                                                                                                              |
| `motion.ts`                | One place that knows whether the visitor wants things to move. With `prefers-reduced-motion` nothing plays by itself, and pointing at a picture doesn't start it                        |

Without JavaScript the film is a picture, and each picture on the wall is a link
to the large one.

The wall is a pattern of twelve that repeats, and the last row fills up whatever
is left over. So it works with any number of visualizers, and nothing has to be
changed when one is added.

## Pictures and films

All of them are drawn by the app's own code and none is a mock-up.
`scripts/pictures.json` says which moment of which song each one shows, and
`scripts/pictures.mjs` has `scripts/visualizers` at the root of the repo draw it.
Which visualizers there are, their names and their taglines come from the app's
registry, into `src/data/visualizers.json`.

```sh
npm run pictures                   # everything: half an hour to an hour
npm run pictures silk ink          # the stills and loops of two visualizers
npm run pictures film              # only the film
```

It needs what building the app needs, and `ffmpeg` with `libsvtav1` and `libx265`.
A visualizer without a line in `pictures.json` gets the usual moment and an
alternative text made of its tagline. Give it a line, because every picture has a
better moment than that. Those of a visualizer that is gone from the registry are
deleted.

Films are AV1 for browsers that have it and HEVC for Safari. Phones get a smaller
edition of the one at the top. The loops have no sound in them, and none is loaded
before somebody points at it or has it in the middle of a phone.

The build stops at a visualizer in `visualizers.json` that has no picture or loop,
because the page would count one more than it shows.

The app's window and its controls are on no picture here. Those would come from
`make screenshots`, which needs a Mac with somebody logged in.

## Icons and the card for links

`public/img/*` and the favicons are generated from the app icon, and `og.jpg` from
the first picture of the film with the wordmark over it. If either changes:

```sh
npm run assets
```

The icon comes from `../assets/Icon Exports/`, which `make app-icon` at the root
of the repo draws together with the icon itself.

## Design

Colors and type are in `src/styles/global.css` under `@theme`, and `DESIGN.md` at
the root of the repo says why they are what they are. The page is black because
the canvas is, so the pictures have no edge. The one color of its own is the
magenta of the icon. It is for the download, for what has the focus and for the Drop.

Syne is for headlines and IBM Plex Sans for the rest, self-hosted and preloaded
through Astro's fonts API.
