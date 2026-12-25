# Vendored: Caelestia's preset colour schemes

The `<name>/<flavour>/<mode>.txt` files in this directory are copied,
unmodified, from
[caelestia-cli](https://github.com/caelestia-dots/cli)'s
`src/caelestia/data/schemes` directory, at commit
`e4ab3b8` (the last commit before the python package was replaced by the
compiled C++ rewrite).

They are bundled into Airlock's binary (see `build.rs`'s
`bundled_schemes.rs` generation) because caelestia-cli is now a compiled
binary and these presets live only inside libcaelestia, which Airlock
deliberately does not link: libcaelestia is 0.x with an unstable C++ ABI,
and a break would stop the greeter starting. On-disk copies (e.g. the
python package's site-packages, `/usr/share/caelestia/schemes`) still take
precedence when present.

caelestia-cli is licensed under the GNU General Public License v3.0 (see
the repository root [LICENSE](../../LICENSE), which Airlock itself is also
licensed under). Copyright for these files belongs to the caelestia-dots
project and its contributors.
