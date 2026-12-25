# Third-Party Notices

This package integrates or provisions the following third-party runtime components:

1. **Eclipse Temurin (OpenJDK 17)**
   - Source: https://adoptium.net/
   - License: GNU General Public License, version 2, with the Classpath Exception (GPLv2+CE).
   - Used on desktop platforms (Windows, Linux, macOS) when executing JVM-based extension ecosystems.

2. **crypto-js (v4.2.0)**
   - Source: https://github.com/brix/crypto-js (vendored minified bundle in `lib/src/runtime/js/crypto_js_bundle.dart`).
   - License: MIT License.
   - Evaluated inside isolated Nuvio QuickJS contexts to provide `AES`, `HmacMD5`, modes, paddings, and encodings without a Node.js runtime.

