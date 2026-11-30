fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios set_version

```sh
[bundle exec] fastlane ios set_version
```

Set marketing version (e.g. fastlane set_version version:4.0.0)

### ios bump_build

```sh
[bundle exec] fastlane ios bump_build
```

Bump build number to App Store Connect latest + 1

### ios beta

```sh
[bundle exec] fastlane ios beta
```

Build and upload a TestFlight beta (pass skip_prompts:true to reuse the saved notes)

### ios release

```sh
[bundle exec] fastlane ios release
```

Build and submit to App Store review (skip_prompts:true reuses fastlane/metadata/*/release_notes.txt; submit:false uploads without submitting)

### ios submit

```sh
[bundle exec] fastlane ios submit
```

Submit an already-uploaded build for review without rebuilding (fastlane submit build:5 [version:4.0.0])

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
