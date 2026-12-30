# Synesthia — one entry point for every build, asset, and release command.
#
# `make` (or `make help`) lists the targets. Each target is a thin wrapper
# around xcodebuild or a script in scripts/; the scripts remain runnable
# directly, and their own `--help`/header comments are the detailed reference.
#
# Overridable variables:
#   CONFIGURATION   Debug (default) | Direct | Release — see docs/distribution.md
#   DESTINATION     xcodebuild -destination for `make test`
#   ARGS            Extra flags forwarded to the script a target wraps
#   BUMP            patch (default) | minor | major | an explicit version, for `make bump`
#   V               Version for `make mirror-release`; defaults to the one in VERSION

SHELL := /bin/bash
.DEFAULT_GOAL := help

# One after another, also with `-j`. The gate checks what it has just built, and
# xcodebuild uses every core by itself.
.NOTPARALLEL:

PROJECT       := Synesthia.xcodeproj
# Two app targets, two schemes. `Synesthia` is the Mac App Store build and links
# nothing; `Synesthia Direct` links Sparkle and is what ships from the website.
# See docs/distribution.md.
SCHEME        := Synesthia
DIRECT_SCHEME := Synesthia Direct
CONFIGURATION ?= Debug
# Both make a Synesthia.app, and in one configuration they make it in the same
# folder, out of each other's parts (CLAUDE.md, "Two app targets"). So whoever asks
# for `Direct` gets the target that ships in it.
APP_SCHEME     = $(if $(filter Direct,$(CONFIGURATION)),$(DIRECT_SCHEME),$(SCHEME))
DESTINATION   ?= platform=macOS
ARGS          ?=
BUMP          ?= patch
# Empty by default: mirror-github-release.sh falls back to VERSION when given
# no argument, which is what you want right after a release.
V             ?=

# Where xcodebuild actually put Synesthia.app for $(CONFIGURATION). Resolved
# lazily (`=`, not `:=`) so targets that never need it don't pay the ~2 s.
BUILT_PRODUCTS_DIR = $(shell xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
	-configuration $(CONFIGURATION) -showBuildSettings 2>/dev/null \
	| awk -F' = ' '/ BUILT_PRODUCTS_DIR = /{print $$2; exit}')

# swift-format ships inside the Xcode toolchain (`swift format`, no install
# step), configured by .swift-format at the repo root. Everything Swift we own
# — the app, the tests, and the tools in scripts/.
SWIFT_FORMAT  := swift format
SWIFT_SOURCES := Synesthia SynesthiaTests scripts/shotkit.swift scripts/songs scripts/visualizers \
	scripts/probes

# CI runners have no signing identity and no provisioning profile, so automatic
# signing fails before a single file compiles. Ad-hoc signing (`-`) still
# satisfies the sandbox, which is all `make test` needs. GitHub Actions (and
# most other CI) exports CI=true; locally this is empty and nothing changes.
ifdef CI
SIGNING := CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=
# xcodebuild hands the tests what begins like this, without the prefix. The one that asks
# Music Understanding itself doesn't run there.
export TEST_RUNNER_CI := $(CI)
# Hundreds of tests follow a visualizer through minutes of music, frame by frame, which takes a
# runner a quarter of an hour without the optimizer. `assert` counts all the same. Only the app is
# compiled with it, because the tests themselves would take ten minutes that way and run no faster.
# On a Mac where somebody works, a build has to be quick after a change to one file, and this one isn't.
OPTIMIZED := SWIFT_OPTIMIZATION_LEVEL='$$(LEVEL_$$(TARGET_NAME))' LEVEL_Synesthia=-O LEVEL_SynesthiaTests=-Onone \
	SWIFT_COMPILATION_MODE='$$(MODE_$$(TARGET_NAME))' MODE_Synesthia=wholemodule MODE_SynesthiaTests=singlefile \
	OTHER_SWIFT_FLAGS='$$(inherited) -assert-config Debug'
endif

.PHONY: help build bump build-direct run test clean app-path \
        install healthcheck check-build check-judge check-registry check-appcast metal-toolchain \
        lint format \
        visualizers build-visualizers probes \
        demo-track demo-map test-songs app-icon screenshots check-metadata \
        appstore appstore-upload direct direct-fast bump version \
        sparkle-keys appcast publish-release publish-dry-run \
        mirror-release mirror-release-dry-run \
        sync-labels sync-labels-dry-run

help: ## List the available targets
	@printf '\033[1mSynesthia\033[0m — make targets\n\n'
	@awk 'BEGIN { FS = ":.*## " } \
	     /^# ==/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 8); next } \
	     /^[a-zA-Z0-9_-]+:.*## / { printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2 }' \
	     $(MAKEFILE_LIST)
	@printf '\nVariables: CONFIGURATION=%s  DESTINATION=%s  ARGS=…\n' \
	     '$(CONFIGURATION)' '$(DESTINATION)'

# ==== App

build: ## Build the app (CONFIGURATION=Debug by default; Direct is the Sparkle-enabled one)
	xcodebuild -project $(PROJECT) -scheme "$(APP_SCHEME)" -configuration $(CONFIGURATION) $(SIGNING) build

# In Direct unless told otherwise, not in Debug like everything else, where it would
# share a folder with `make build` and `make test`.
build-direct: CONFIGURATION = Direct
build-direct: ## Build the Sparkle-enabled direct app (CONFIGURATION=Direct by default)
	xcodebuild -project $(PROJECT) -scheme "$(DIRECT_SCHEME)" -configuration $(CONFIGURATION) $(SIGNING) build

run: build ## Build and launch the app
	open "$(BUILT_PRODUCTS_DIR)/Synesthia.app"

test: ## Run the SynesthiaTests suite
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)' $(SIGNING) $(OPTIMIZED)

clean: ## Clean the Xcode build and everything in build/, the runs of `make visualizers` too
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) clean
	rm -rf build

app-path: ## Print the built app's path for the current CONFIGURATION
	@echo "$(BUILT_PRODUCTS_DIR)/Synesthia.app"

# ==== Checks

install: ## Install npm dependencies: root formatting tools
	npm install

# The PR quality gate: what .github/workflows/healthcheck.yml runs on the
# macOS side, as `make install && make healthcheck`. Order matters — the cheap
# check fails first. `web/` is its own project and is gated separately.
#
# `build-visualizers` only compiles that tool. What it measures depends on the Mac and
# takes minutes, so running it is up to whoever changes a visualizer.
#
# After the tests it builds the two apps as they ship. Release is the only one that
# compiles without MUSIC_APP_SOURCE. Then `check-build` looks into those two and
# into the Debug app that `make test` left behind.
#
# The last step gives it that Debug app as a Direct one. It has to object, to the flag
# and to the way the app gets at the Players, or it is looking in the wrong place and
# would pass anything.
healthcheck: metal-toolchain lint check-judge check-registry check-appcast build-visualizers build-score-clock build-song-map test ## Everything a PR has to pass: toolchain, lint, tests, both apps as they ship
	$(MAKE) build check-build CONFIGURATION=Release
	$(MAKE) build-direct check-build CONFIGURATION=Direct
	$(MAKE) check-build CONFIGURATION=Debug
	@app=$$($(MAKE) -s --no-print-directory app-path CONFIGURATION=Debug); \
	out=$$(./scripts/check-build.sh "$$app" Direct 2>&1 || true); \
	if ! grep -q 'FAIL.*PLAYER_INTEGRATION' <<<"$$out" \
	    || ! grep -q 'FAIL.*link "ShazamKit' <<<"$$out" \
	    || ! grep -q 'FAIL.*scripting-targets' <<<"$$out"; then \
		echo "$$out" >&2; \
		echo "error: check-build.sh took a local build for one that ships" >&2; \
		exit 1; \
	fi; \
	echo "check-build.sh turns down the Debug app as a Direct one, as it should"

check-build: ## Check the built app: macOS, processor, and nothing in it that only local builds have
	./scripts/check-build.sh "$(BUILT_PRODUCTS_DIR)/Synesthia.app" $(CONFIGURATION)

# Whether what counts how good a Beat Clock is can itself be trusted. It is plain Python, so
# that it needs nothing that CI doesn't have. The songs themselves are checked by `make test`.
check-judge: ## Check the judge of the Beat Clock with clocks whose score is known
	python3 scripts/songs/test_judge.py

# The script reads the registry's source, and nothing else notices when it no longer can.
check-registry: ## Check that `make screenshots` finds every visualizer, without starting anything
	./scripts/take-screenshots.sh --list

# The check itself only runs when a feed is made or published, which is months apart.
check-appcast: ## Try the check that keeps 1.4.0 in the feed for macOS 15 and 26 on made-up feeds
	./scripts/check-appcast.py --self-test

# The shaders compile at build time, and without the Metal Toolchain the
# build fails on them with nothing to say the toolchain is the cause; it reads as
# a shader bug. The component is a separate download per Xcode release, so a
# fresh Xcode always starts without it. Checked rather than downloaded here: the
# download is large and the machine's owner decides when to take it (CI does it
# in its own step). Output is captured and matched with a herestring, not piped
# into `grep -q`, for the pipefail/SIGPIPE reason in CLAUDE.md.
metal-toolchain: ## Fail fast if this Xcode's Metal Toolchain is not installed
	@out=$$(xcodebuild -showComponent MetalToolchain 2>&1 || true); \
	if ! grep -q '^Status: installed' <<<"$$out"; then \
		echo "$$out" >&2; \
		echo "error: the Metal Toolchain is not installed for this Xcode;" \
			"run: xcodebuild -downloadComponent MetalToolchain" >&2; \
		exit 1; \
	fi

lint: ## Check formatting without writing: Prettier, then swift-format --strict
	npm run format:check && $(SWIFT_FORMAT) lint --configuration .swift-format \
		--recursive --parallel --strict $(SWIFT_SOURCES)

format: ## Reformat in place: Prettier, then swift-format (.swift-format)
	npm run format && $(SWIFT_FORMAT) --configuration .swift-format \
		--recursive --parallel --in-place $(SWIFT_SOURCES)

# ==== Visualizers  (docs/visualizers.md)

visualizers: build-visualizers ## Draw and measure the visualizers (ARGS="nebula --only sheet"; ARGS=--help explains)
	./build/visualizers/tool/visualizers $(ARGS)

build-visualizers: ## Compile the tool behind `make visualizers`, without running it
	./scripts/visualizers/build.sh

# ==== Songs  (scripts/songs/README.md)

.PHONY: score-clock print-score build-score-clock song-map build-song-map

score-clock: ## Say how well the app's Beat Clock does on the test songs (ARGS="house"); fails below 95%
	@./scripts/songs/score-clock.sh $(ARGS)

# `make visualizers` prints it first and goes on, however bad it is. Whoever has ARGS for it is
# after something else.
visualizers: $(if $(ARGS),,print-score)

print-score:
	-@./scripts/songs/score-clock.sh

build-score-clock: ## Compile the tool behind `make score-clock`, without running it
	@./scripts/songs/score-clock.sh --build-only

song-map: ## Make the Song Map of a file as the app does, and print its Sections and Drops (ARGS="<file>")
	@./scripts/songs/song-map.sh $(ARGS)

build-song-map: ## Compile the tool behind `make song-map`, without running it
	@./scripts/songs/song-map.sh --build-only

# ==== Assets

demo-track: ## Regenerate the Demo Track, what is known about it and its Song Map (needs uv)
	python3 scripts/make_demo_loop.py
	./scripts/songs/demo-map.sh

demo-map: ## …only the Song Map, after a change to its rules, and check it against the song (needs uv)
	./scripts/songs/demo-map.sh

test-songs: ## Regenerate the songs in SynesthiaTests/Songs and what is known about them (needs uv)
	./scripts/songs/make.sh

app-icon: ## Make Icon.icon, IconDebug.icon and assets/Icon Exports (needs Node)
	node scripts/make-app-icon.mjs

screenshots: ## Capture every visualizer into web/src/assets/screenshots/<run>, incl. App Store sizes
	./scripts/take-screenshots.sh $(ARGS)

# ==== What only a person can answer

probes: ## Build and open the app that asks a person (ARGS=events|check|score; scripts/probes/README.md)
	./scripts/probes/probes.sh $(ARGS)

# ==== Release  (docs/distribution.md)

appstore: ## Archive + validate the Mac App Store build (Release config)
	./scripts/build-appstore.sh $(ARGS)

appstore-upload: ## …and upload it to App Store Connect
	./scripts/build-appstore.sh --upload

direct: ## Archive, sign, notarize, staple and package the direct build (Direct config)
	./scripts/build-direct.sh $(ARGS)

direct-fast: ## Same, but skip notarization (local smoke test)
	./scripts/build-direct.sh --skip-notarize

bump: ## Cut a release: bump BUMP=patch|minor|major|<version>, draft notes, commit, tag
	./scripts/bump-version.sh $(BUMP) $(ARGS)

version: ## Print the current marketing version and build number
	@cat VERSION

sparkle-keys: ## One-time: create the Sparkle EdDSA signing key and print the public half
	./scripts/sparkle-keys.sh $(ARGS)

appcast: ## Regenerate the signed Sparkle appcast into build/releases (does not publish)
	./scripts/make-appcast.sh $(ARGS)

publish-release: ## Upload the DMGs, appcast and latest.json to the R2 bucket
	./scripts/publish-release.sh $(ARGS)

publish-dry-run: ## …show what publish-release would upload, without uploading
	./scripts/publish-release.sh --dry-run

mirror-release: ## Mirror a published version to GitHub Releases (V=1.2.1; R2 stays authoritative)
	./scripts/mirror-github-release.sh $(V) $(ARGS)

mirror-release-dry-run: ## …show what mirror-release would write, without writing it
	./scripts/mirror-github-release.sh $(V) --dry-run

check-metadata: ## Check docs/app-store-metadata.md against App Store field limits
	python3 scripts/check-metadata.py

# ==== Project management  (docs/autonomy.md)

sync-labels: ## Apply .github/labels.yml to the repository (idempotent, never deletes)
	./scripts/sync-labels.sh $(ARGS)

sync-labels-dry-run: ## …show which labels would be created or updated
	./scripts/sync-labels.sh --dry-run
