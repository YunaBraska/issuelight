.PHONY: build test run check package

XCODE = xcodebuild -project IssueLight/IssueLight.xcodeproj -scheme IssueLight \
	-configuration Debug -destination 'platform=macOS' -derivedDataPath .build/local

build:
	$(XCODE) build CODE_SIGN_IDENTITY=-

test:
	swift test --package-path Packages/IssueLightCore
	$(XCODE) test CODE_SIGNING_ALLOWED=NO

run: build
	open .build/local/Build/Products/Debug/IssueLight.app

check:
	sh scripts/check.sh

package:
	MACOS_SIGNING_IDENTITY=- MACOS_NOTARY_PROFILE= MACOS_UPDATE_PRIVATE_KEY= MACOS_UPDATE_PUBLIC_KEY= \
		sh scripts/package.sh "$$(date -u +%Y.%m.%d | sed 's/\.0/./g')"
