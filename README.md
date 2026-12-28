# SAFO TV — native iOS (SwiftUI)
Unsigned IPA is built by GitHub Actions on a macOS runner
(.github/workflows/build-ipa.yml): XcodeGen -> xcodebuild
CODE_SIGNING_ALLOWED=NO -> Payload/SAFOTV.app -> SAFO-TV-unsigned.ipa
artifact. Sign the IPA in a signing store and install.
Bundle id com.safo.tv, iOS 16+, ATS arbitrary loads (HTTP preset server).
No credentials in repo; user enters username/password in-app.
