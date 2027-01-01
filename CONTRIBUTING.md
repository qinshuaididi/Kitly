# Contributing to Kitly

Thanks for helping improve Kitly. The project favors native APIs, a small runtime footprint, and predictable local data handling.

## Workflow

1. Open an issue for substantial changes and describe the problem before proposing a large patch.
2. Fork the repository, create a focused branch, and make one coherent change.
3. Generate the app icons, then run `./build.sh` and `./test.sh` on a Mac with Xcode.
4. Test affected interactions with synthetic clipboard entries and screenshots, and record the macOS version, architecture, and Xcode version.
5. Open a pull request with the motivation, implementation outline, verification, and any limitations.

For screenshot changes, check cancel/save/copy behavior, Retina scaling, and the relevant permission states. For memory changes, use comparable release builds, identical input, and report measurements rather than claiming an unmeasured improvement.

Do not commit signing keys, generated binaries, personal IDE files, logs, actual clipboard history, or test images containing private information. Respect macOS permission controls; do not work around device policy.
