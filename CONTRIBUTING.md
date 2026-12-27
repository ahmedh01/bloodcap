# Contributing to BloodCap

Thanks for helping. Bug reports, ideas and pull requests are all welcome.

## Report a bug or suggest something

[Open an issue](https://github.com/ahmedh01/bloodcap/issues/new/choose). Check first that nobody has reported it
already. Screenshots and recordings help, but look them over for anything private before you attach them.

Do not open an issue for a security problem. See [SECURITY.md](SECURITY.md).

## Set up

Follow [Build and open](README.md#build-and-open) in the README. If your shell cannot find `blood`, add it to your path:

```bash
export PATH="$HOME/.blood/bin:$PATH"
```

`scripts/bundle.sh` makes `build/BloodCap.app` without touching the copy in `/Applications`.
The [Code](README.md#code) section of the README says what each folder is for.

## Test

Run the unit tests. They are quick and need no permissions:

```bash
blood test
```

Then run the full check. It needs Python 3 and `ffprobe`, which comes with FFmpeg (`brew install ffmpeg`):

```bash
scripts/check.sh
```

It records, edits, plays and exports for real, using a made-up picture in place of the screen, and opens BloodCap
windows while it runs. It works in a temporary folder and leaves your own projects alone. The last line says where its
files are, including pictures of the windows in `ui/`.

## Make a release

For maintainers. Raise `VERSION` in `core/model.blood` and commit it. Then:

```bash
scripts/release.sh
```

It makes `build/release/BloodCap-VERSION.dmg`, signed and approved by Apple, and publishes nothing. It needs a
"Developer ID Application" certificate, and once `xcrun notarytool store-credentials bloodcap`. With `--try` it makes
the file without Apple's approval, which is enough to test it on your own Mac.

## Send a pull request

- For anything big, open an issue first so we can agree on the approach.
- Keep each pull request to one change.
- Add or update a test when you change how something behaves.
- Update the README when you change something people see or use.
- For a change to the windows, add a before and after picture.

By contributing, you agree that your work is shared under the [MIT license](LICENSE).
