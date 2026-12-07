DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
PROJECT := FiPlayerXcode/FiPlayer.xcodeproj
SCHEME := FiPlayer
DESTINATION := platform=macOS,arch=arm64
DERIVED_DATA ?= /tmp/FiPlayerDerivedData
CODE_SIGNING_ALLOWED ?= NO

.PHONY: build test clean

build:
	DEVELOPER_DIR="$(DEVELOPER_DIR)" xcodebuild \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration Debug \
		-destination "$(DESTINATION)" \
		-derivedDataPath "$(DERIVED_DATA)" \
		CODE_SIGNING_ALLOWED="$(CODE_SIGNING_ALLOWED)" \
		build

test:
	DEVELOPER_DIR="$(DEVELOPER_DIR)" xcodebuild \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration Debug \
		-destination "$(DESTINATION)" \
		-derivedDataPath "$(DERIVED_DATA)" \
		-only-testing:FiPlayerTests \
		CODE_SIGNING_ALLOWED="$(CODE_SIGNING_ALLOWED)" \
		test

clean:
	DEVELOPER_DIR="$(DEVELOPER_DIR)" xcodebuild \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-derivedDataPath "$(DERIVED_DATA)" \
		clean
