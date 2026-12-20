# Changelog

## 1.0.1

- **Fixed the launch crash (bug_type 309, SIGABRT).** The crash log pinned it exactly: `-[LSApplicationWorkspace installedApps]: unrecognized selector sent to instance`, raised from `InstallLedger.reconcile()` during the first SwiftUI render — on this iOS build Apple no longer answers the private `installedApps` selector, and the app performed it blind (Swift cannot catch ObjC exceptions, so the exception went straight to `abort()`). The installed-probe now (a) checks `responds(to:)` before ever performing a dynamic selector, (b) wraps every private call in a new ObjC exception guard (`ObjCRuntimeGuard`), (c) falls back through three bulk-list selector names and then the per-app `applicationForBundleIdentifier:` query, and (d) treats "probe failed" as unknown instead of "not installed", so a failing probe can never wipe the install record and flip real installs back to GET. A probe that can't answer degrades gracefully; it can no longer kill the app.
- **Fixed the TestFlight catalog silently coming back empty.** The enrolled-betas list only iterated Apple's `{"data":{"apps":[…]}}` envelope shape; when the service answers the top-level `{"apps":[…]}` shape the code computed the fallback slice but never used it. The list now reads whichever shape arrives.
- Re-launch now actually reaches the UI on locked-down hosts, which means the uninstall-aware OPEN/cloud pills, the foreground re-probe and every state fixed in 1.0 run on those devices for the first time.

## 1.0

- **TestFlight is real.** The app now implements Apple's actual TestFlight service protocol inside the Go core (cross-checked against three independent working implementations and Apple's live servers): `POST /v1/session/authenticate` with the signed-in Apple ID's cookies and a Store AMD device proof, per-request signing via `X-Session-Id` / `X-Request-Id` / `X-Session-Digest = SHA1(sessionId + requestId + dsid + salt)`, public-link resolve and accept on `v3/accounts/{account}/ru/{code}` (`PUT {"userAction":"ACCEPTED"}`), the enrolled-beta catalog on `v4/accounts/{account}/apps`, per-app build details on `v3/accounts/{account}/apps`, and the FairPlay download authorisation on `v2/accounts/{account}/apps/{app}/builds/{build}/install` with a device `kbSync`.
- **Invites join for real — no more redirects.** Pasting `5ek6GU1E` or a whole `testflight.apple.com/join/…` link resolves the beta (name, developer, per-platform compatibility, status: OPEN / FULL / DISABLED / NO_BUILDS / WITHDRAWN) and accepts the invite with the signed-in Apple ID in one tap. A beta that is full or closed explains itself instead of "invalid".
- **The TestFlight tab lists your betas** the way the official app does — Testing and Previously Tested — with each beta's active build, size and days-until-expiration. The list loads from Apple's catalog on open and on pull-to-refresh; TestFlight sessions are cached and transparently re-authenticated when they expire.
- **TestFlight builds download and install like store apps.** Tapping Download authorises the build for this device (kbSync proof), streams the FairPlay package from Apple's CDN with progress and cancellation, writes the per-tester licence (sinf) into the IPA, and hands it to the same local installer. Finished builds land in Downloads and flip to OPEN once installed.
- **Fixed uninstalled apps still showing OPEN, for real this time.** The installed-probe now has four layers: LaunchServices, the private LSApplicationWorkspace installed list (with a short cache), the install ledger, and the URL-scheme whitelist — and the ledger record is only trusted when no system probe can contradict it, so a deleted app always falls back to the store's cloud/GET state. The TestFlight rows use the same probe, so betas installed by the official TestFlight app show OPEN too.
- The old `TestFlightKit` scaffold (join-page parsing, deep-link hand-off, unverified endpoint stubs) is gone; the tab's UI matches the store's cards and pills instead of promising "pending capture" states.

## 0.9

- **Fixed TestFlight invites always saying "invalid"** (root cause verified against Apple's live servers): the redemption hit `testflight.apple.com/v3/invites/{code}`, a route that does not exist — Apple answers the same generic 404 as for a bogus path. Redemption now fetches the real public join page (`testflight.apple.com/join/{code}`, verified with a live invite: valid → 200 with the app's name and icon in the page's title and meta tags, invalid → 404), accepts whole `testflight.apple.com/join/…` links pasted as-is, and a "Join in the TestFlight app" button hands the verified code to the official app via `itms-testflight://` (Safari fallback), which is the one joining step Apple only exposes authenticated.
- **Fixed uninstalled apps still showing OPEN.** The install ledger never expired entries, and the install probe consulted that same stale record. A new reconcile step re-checks every recorded install against LaunchServices/the scheme probe when the app launches and whenever it comes back to the foreground, so deleting an app from the Home Screen flips its pill to the App Store's GET/cloud state the next time you look — no re-entering the page. Probes that can't answer (no LaunchServices, no known scheme) keep the record instead of guessing.
- **Featured cards, chart rows and search rows retapped.** The action pill used to be a Button nested inside the card's own Button, which made big featured cards eat taps. Every card/row is now a single tap surface with the pill as a sibling button: tapping anywhere (title, artwork, bottom strip) opens the product page, the pill still acts on its own, and MiniAppCard's dead title area is tappable too.
- The product page header and every store pill re-probe install state when the app becomes active, so OPEN appears after installing and disappears after deleting without leaving the page.

## 0.8

- **TestFlight is a dedicated tab.** A self-contained `TestFlightKit` module plugs into the app's Apple ID session, device identity and OTA installer through clean protocols. Public invite codes redeem for real against `testflight.apple.com/v3/invites` today; device registration (with Apple's 30-device tester cap checked up front), enrolled-beta lists and build manifests are fully scaffolded and flip on after proxy-capture verification, with the UI saying exactly what is pending. Build downloads stream the encrypted `.ipa` to disk with progress and hand off to the same itms-services installer; every `.ipa` lands in Downloads too.
- **Fixed the featured cards not responding to taps.** The big Today/featured artwork cards ignored taps entirely — only the small Get pill worked. Tapping anywhere on the card now opens the product page, like tapping a store story, while the pill still acts on its own.
- **Fixed OPEN not appearing after an install.** Installing a downloaded app used to leave GET/INSTALL on screen until you left the page and came back. A new install ledger publishes installs the moment they start, so every observing surface — the product page header, all store pills, and the Downloads list — flips to OPEN instantly. Downloads rows show OPEN for installed apps, with Reinstall and Delete in the long-press menu.
- Light tap feedback on Get/Install/Open/pill buttons, matching the store's feel.

## 0.7

- **The store front matches the current App Store, screen by screen.** The Search tab now opens on the store's landing page: Suggested apps with Get pills, and the Browse grid of gradient category cards (Top Downloaded Apps/Games, Top-Selling Apps/Games, Productivity, Photo & Video, Utilities, Social Networking and more) that each open a real category chart. Typing shows live suggestions; submitting shows the store's full result rows with ratings, the developer, the "No. 4 Utilities" chart badge and the three-screenshot strip under each result.
- **The product page follows the store's app page**: the icon, name and subtitle sit together with the Get / cloud button under the text (where the store puts it), the info strip is the store's RATINGS | AGE RATING | CHART | DEVELOPER (with stars under the rating and the chart position when the charts know the app), screenshots are big rounded cards, What's New shows "Version … 3d ago" with the store's relative age, and the "What's New ›" title itself opens the version history.
- **Fixed the wrong button state on the app page**: an app the Apple ID already owns showed GET even though the page said it was owned. Ownership now switches the header to the cloud download icon for free and paid apps alike, exactly like the store; GET stays for apps that aren't owned, OPEN for installed apps, and the price button wears the same capsule as the store's price buttons.
- **Fixed the Get button look in dark mode**: like the real store, dark mode shows the grey capsule with blue "Get" text instead of the solid blue pill; light mode keeps the blue pill.
- **Games and Apps gained the store's genre chips** (Action, Racing, Strategy, Puzzle… on Games; Productivity, Photo & Video, Utilities, Social Networking… on Apps), each opening its own category chart, plus a "What We're Playing ›" list under the featured card and "2026 Top Free Games Chart ›"-style chart headers.
- **Today's cards are story cards**: blue eyebrow, headline and subhead above the artwork card, with the app row laid over the artwork's bottom edge like the store's featured cards.
- **The Store region picker moved to Settings** (Settings › Store › Store region), so the Search page looks exactly like the store's; changing the region still re-runs an open search. The search field gained the store's placeholder ("Games, Apps, Stories and More") and mic icon.
- **Search is faster**: suggestions stream in as you type after a short debounce, and every result row carries its rating, category and screenshots straight from the search response without extra requests.
- The more/less toggle on the product page only appears when the text is actually long, and legacy favourites/recents saved by older versions still load (the app data model is backward compatible).

## 0.7

- **The Games and Apps charts load in every region again.** Apple switched off the old games chart feeds (they answer HTTP 400 in every storefront now), which left the Games tab saying charts aren't available. The charts now come from Apple's genre-filtered all-apps feeds (Games, genre 6014), which still work everywhere, with Apple's marketing feeds as a fallback for the Apps tab.
- **The GET button shows up instantly on an app's page.** The page used to show a loading pill until Apple's slow licence check answered, which took seconds. The button now follows the App Store: GET appears at once (or the price for paid apps), the licence check runs in the background, and the button upgrades itself to the cloud icon only when the Apple ID is known to own the app. Installed apps show OPEN right away.
- **Fixed the cloud icon showing for apps that aren't purchased**: in Community-server mode every app's page claimed the Apple ID owned it. It now shows GET, and tapping GET acquires the licence (or reuses it) and starts the newest version's download immediately.
- **Fixed sign-in hanging on "Waiting for Apple…"**: a watchdog now cancels a sign-in that stops reporting progress for 90 seconds and explains what to do, instead of spinning forever. Anything already downloaded is kept, so the retry picks up where it stopped.
- **Removed Apple Arcade.** The store front is Today, Games, Apps and Search, like the real App Store without Arcade.
- **Fixed the Today cards' clipped titles**: the app name used to be cut off at the card's top edge because the blurred artwork made the card taller than its frame; the artwork now fills exactly the card.
- **Fixed the Top Charts' rank numbers**: the numbered lists on Games and Apps skipped ranks 2 and 3 (the featured card's neighbours). The list now runs 2, 3, 4… without gaps.
- **Speed-ups**: Apple's version list starts the moment an app's page opens (it used to wait for the version server first), so the licence check and the version history finish earlier; the version server's timeout is shorter so a slow or dead server no longer delays the page; opening another app cancels the previous app's lookups, so a slow answer can never land on the wrong page.

## 0.6

- **Tapping an app opens its page; the buttons act.** The old search rows sent every tap — even a tap on GET — into the product page. Now the row itself opens the product page (so the description can be read), and the GET / price / OPEN pill acts exactly like the App Store's: GET acquires the licence (free apps) and downloads the newest version right where you tapped, without opening anything. A spinner pill replaces GET while it works, and the row's own progress ring with a stop square follows the download.
- **The whole store front is here**: five tabs like the iOS App Store — **Today**, **Games**, **Apps**, **Arcade** and **Search**. Today shows featured cards with the app's artwork behind them, a Popular Right Now strip and Recently Viewed; Games and Apps show the real Top Charts (Top Free and Top Paid, numbered like the store's charts) from Apple's public chart feeds; Arcade has its own hero banner and a grid of games. Everything feeds the same product page, GET pills and installed detection.
- **Account page from the profile button**: the top corner of every store page now has a profile avatar (your Apple ID's initial) and — while something is downloading — the App Store's circular progress indicator that opens Downloads. The avatar opens an Account sheet holding Downloads, Console, Settings and Sign Out, replacing the old tab bar slots and keeping all five store tabs on screen.
- **Every download state has the store's icon**: GET for free apps, the price for paid ones, OPEN for installed apps (brings the app forward), the cloud button for owned apps, the ring with a stop square while downloading, and INSTALL for a downloaded IPA waiting in Downloads.
- **Trending searches**: the Search tab suggests the region's most popular apps as chips that fill the field and search, like the App Store's suggestions.
- **Product page additions**: a Preview caption above the header, a full-screen screenshot viewer (tap any screenshot to page through it on black), and a "More by …" carousel with the developer's other apps.
- Long-press any app row for quick actions: add to Favourites, share the app's App Store link, open it on apple.com, and copy the App ID or bundle ID.
- Charts follow the store region, refresh by pulling down, and are cached for six hours so tabs open instantly.
- The update banner moved to Today, styled as a card.

## 0.5

- **The fast version server is always contacted first**: opening an app now asks the community version server before Apple's slower official list, so the version selector fills in within seconds while Apple's call keeps loading in the background. Apple's list then confirms the order, the true latest version and the licence.
- **New setting - Default version server** (Settings › Versions): Automatic (community server first, then Apple - recommended), Community server only (fastest; Apple is contacted when a download starts, which is where the licence is checked), or Apple (official) only.
- **Fixed the build**: the 0.4 release failed to compile on CI (a Picker without a selection binding, a Section initialised two ways at once, a nil returned from a non-optional String, and a console call off the main actor). These are fixed - the Picker bug was also why the Store region row never kept the region you picked.
- **The Store region picker works again**: it now binds to the chosen region, shows it on the row and remembers it.
- **Pull to refresh on the product page**: fills in new versions and dates without blanking the page.
- **Share button on the product page**, next to the favourite star: shares the app's App Store link.
- **Copy Version ID / Copy Version Number**: long-press any version in the history list.
- **Updated row** in the product page's Information table, showing when the current version shipped.
- **Clear version cache** (Settings › Troubleshooting) when version dates look wrong; they refill as you scroll.
- The version history header says where its list came from ("· version server" when the community server provided it).

## 0.4

- **No more prompts when opening an app**: tapping a search result (or a favourite or recent) opens the product page right away, and the versions load in the background from the version server. The "Load versions" alert is gone.
- **The product page is a real App Store page**: header with a large icon and the GET / OPEN / cloud / price button, an Age | Size | Developer strip, a screenshot carousel, What's New with Apple's release notes (more/less), the Description, Ratings & Reviews with the average and star count, and the full Information table (size, category, compatibility, age rating, languages, price, seller, copyright). All of it comes from Apple's public lookup and fills in even for apps this Apple ID has never downloaded.
- **View More Versions**: the long version list no longer sits on the product page. It moved behind a View More Versions link under What's New, into a Version History page where every release keeps its circular download button, the version filter and the year jump menu - all downgrade options stay.
- **Installed apps are detected**, like the App Store: an app installed on this device shows **OPEN** on the product page and in search results, and OPEN brings it to the front. Detection uses LaunchServices, the apps PancakeRestore installed itself, and a scheme list for popular apps. An app the Apple ID owns but hasn't installed shows the App Store's cloud button.
- **GET downloads like the App Store**: tapping GET acquires the licence (free apps only) and immediately downloads the newest version; the header button becomes the App Store's ring with a stop square while it runs, and turns into INSTALL when the IPA is ready. Owned apps download the newest version from the cloud button.
- **Store region moved into its own clean row** (globe, region name, chevron) instead of being squeezed next to the paste button; the paste button now lives inside the search field and only appears when the clipboard holds text and the field is empty.
- Search, Downloads and Sign In pages were re-styled on the plain white background with hairline separators, and the Sign In button became a filled capsule.
- Progress ring, GET pill, circular download buttons and the lag fix (progress in its own store) carry over from 0.3.

## 0.3

- Fixed **Get licence for free apps** when loading versions from Apple: Apple refuses to show the version list of a free app the Apple ID has never downloaded, so the licence is now acquired (free apps only) when loading versions too, and then the download starts normally.
- Paid apps are still never bought: if a paid app has no licence, you get the ordinary message suggesting to get it once from the App Store.
- Fixed getting a licence failing with "execution outside the pinned image".
- New troubleshooting button for "keychain file could not be decrypted": when the encrypted sign-in data on the device is damaged (for example after restoring a backup), Sign In offers a "Remove damaged keychain file" button and Settings gains a Troubleshooting section with the same action, so you can clear the file and sign in again instead of being stuck.
- Parallel downloading (Settings › Downloads, on by default): the Apple components downloaded on the first sign-in are now fetched with split parts over several simultaneous connections, like a download manager such as gopeed. The number of split parts (2-16, default 8) is configurable in Settings. Turning it off restores the single-connection download. It only covers the Apple components; app downloads are unchanged.
- The core logs the active parallel-downloading setting at startup and whenever it changes.
- Release dates now load for versions filled in by the version server too.
- The download prompt shows when the version was released.
- PancakeRestore tells you when a new release is out, and Settings shows your version with a Check for Updates button.
- Share an IPA from Files, Safari or AirDrop to PancakeRestore to add it to Downloads.
- The whole interface was redrawn to look and work like the Apple App Store: a Search tab with grey rounded search fields and GET pills on results, a pushed product page with a large header, blue GET / OWNED buttons and circular download buttons, and Downloads shown as cards with a live progress ring. Downloads no longer make the interface stutter: progress ticks now live in their own store, so only the views that show progress re-render.
- **Get licence for free apps** became a GET button, like the App Store's Get: an app the Apple ID has never downloaded shows GET on its page; tapping it acquires the licence (free apps only) and the version list loads, keeping every downgrade option. Apps the Apple ID already owns show **OWNED** right away.

## 0.2

- Search for apps by name, or paste an App Store link, app ID or bundle ID.
- Choose the store region to search in.
- Favourites and recently opened apps on the Downgrade screen.
- Choose how to load versions each time: the version server (fast), Apple, or enter a version ID manually.
- Get licence for free apps is now on the Downgrade screen.
- Downloads show the app name, version and build, and can all be deleted at once.
- Remember password option: turn it off and your password is never stored.
- Clearer messages for a wrong 2FA code, a wrong password, an ended session and Apple's HTTP 503.
- Reminder to turn off automatic App Updates after installing.
- iPad layout fix.
- iOS 16.4 support.
- Updated to the latest ipatool: faster sign-in, faster version lists and more reliable downloads of Apple's components.

## 0.1

- First release: sign in, list versions, download and install older App Store versions on iOS 17 and later, with no jailbreak or JIT.
