# SPDX-License-Identifier: GPL-2.0-or-later
LIBUSB ?= /opt/homebrew/opt/libusb
APP_LIBUSB ?= .build/portable
.DEFAULT_GOAL := monitor
DRIVER := Vendor/libevc
BUILD := .build
ARCHIVE := $(sort $(wildcard Recorder/*.swift))
PANEL := Diagnostics/CapturePanel.swift $(sort $(wildcard Library/*.swift))
CAPTURE := Diagnostics/Monitor.swift Diagnostics/Signal.swift Diagnostics/CaptureBackend.swift Diagnostics/Preview.swift Diagnostics/LiveAudio.swift
CAPTURE += Diagnostics/AVFoundationCapture.swift Diagnostics/CaptureDevices.swift Diagnostics/CameraSamples.swift Diagnostics/CameraPreview.swift Diagnostics/CameraReport.swift
CAPTURE += Diagnostics/CameraMovie.swift Diagnostics/CameraRecording.swift
UPDATES := $(sort $(wildcard Updates/*.swift))

.PHONY: test-updates test-docs test-publisher release-pr prepare-release release version
test-updates: $(BUILD)/update-tests
	$(BUILD)/update-tests

$(BUILD)/update-tests: Updates/SignedRelease.swift Updates/GitHub.swift Updates/UpdateInstall.swift Tests/UpdateTests.swift
	mkdir -p $(BUILD)
	swiftc -D UPDATE_TESTS -enable-bare-slash-regex -module-cache-path $(BUILD)/module-cache $^ -o $@

test-docs:
	python3 -B Tests/DocumentationTests.py

test-publisher:
	python3 -B Tests/PublisherTests.py
	python3 -B -m unittest Tests.InstallerImageTests

version:
	python3 -B Packaging/publish.py version "$(VERSION)"

release-pr: test-publisher test-docs
	python3 -B Packaging/publish.py pr

prepare-release: test-publisher test-quit
	python3 -B Packaging/publish.py prepare

release: test-publisher test-quit
	python3 -B Packaging/publish.py release

$(BUILD)/release-signer: Updates/SignedRelease.swift Publisher/ReleaseSigner.swift
	mkdir -p $(BUILD)
	swiftc -D UPDATE_PUBLISHER -enable-bare-slash-regex -module-cache-path $(BUILD)/module-cache $^ -o $@

.PHONY: monitor test test-signal-replay preview diagnostic-app test-preview check-app
monitor: $(BUILD)/evc-monitor
preview: $(BUILD)/evc-preview $(BUILD)/VHS.icns

.PHONY: capture-prototype
capture-prototype: preview
	LIBUSB="$(LIBUSB)" sh Packaging/build-prototype.sh

.PHONY: sample
sample: $(BUILD)/evc-sample

.PHONY: live-sample
live-sample: $(BUILD)/evc-live Diagnostics/Info.plist
	mkdir -p "$(BUILD)/VHS Live Sample.app/Contents/MacOS"
	sed -e 's/Tape Shelf/VHS Live Sample/g' -e 's/evc-preview/evc-live/' -e 's/signalmonitor/livesample/' Diagnostics/Info.plist > "$(BUILD)/VHS Live Sample.app/Contents/Info.plist"
	cp $(BUILD)/evc-live "$(BUILD)/VHS Live Sample.app/Contents/MacOS/"
	codesign --force --sign - "$(BUILD)/VHS Live Sample.app"

$(BUILD)/live-sample.o: Diagnostics/Sample.c $(DRIVER)/evc.h
	mkdir -p $(BUILD)
	$(CC) -std=c11 -O2 -Wall -Wextra -DLIVE_SAMPLE -I$(DRIVER) -c $< -o $@

$(BUILD)/evc-live: $(CAPTURE) Diagnostics/LiveSample.swift $(PANEL) $(ARCHIVE) $(BUILD)/evc.o $(BUILD)/live-sample.o Diagnostics/LiveSample.h
	swiftc -O -D PREVIEW -D PREVIEW_TEST -module-cache-path $(BUILD)/module-cache -import-objc-header Diagnostics/LiveSample.h \
		$(filter-out %.h,$^) -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

$(BUILD)/evc-sample: Diagnostics/Sample.c $(BUILD)/evc.o
	$(CC) -std=c11 -O2 -Wall -Wextra -I$(DRIVER) $^ -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

check-app: $(BUILD)/evc-check Diagnostics/Info.plist
	mkdir -p "$(BUILD)/VHS Playback Check.app/Contents/MacOS"
	sed -e 's/Tape Shelf/VHS Playback Check/g' -e 's/evc-preview/evc-check/' -e 's/signalmonitor/playbackcheck/' Diagnostics/Info.plist > "$(BUILD)/VHS Playback Check.app/Contents/Info.plist"
	cp $(BUILD)/evc-check "$(BUILD)/VHS Playback Check.app/Contents/MacOS/"
	codesign --force --sign - "$(BUILD)/VHS Playback Check.app"

$(BUILD)/evc-check: Diagnostics/Monitor.swift Diagnostics/Signal.swift Diagnostics/PlaybackCheck.swift $(BUILD)/evc.o
	swiftc -O -D PLAYBACK_CHECK -module-cache-path $(BUILD)/module-cache -import-objc-header $(DRIVER)/evc.h \
		$^ -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

# The viewfinder may own an active recording. Never replace its bundle in place.
diagnostic-app: personal-app

$(BUILD)/evc.o: $(DRIVER)/evc.c $(DRIVER)/evc.h
	mkdir -p $(BUILD)
	$(CC) -std=c11 -O2 -Wall -Wextra -I"$(LIBUSB)/include/libusb-1.0" -c $< -o $@

$(BUILD)/evc-monitor: Diagnostics/Monitor.swift Diagnostics/Signal.swift $(BUILD)/evc.o
	swiftc -O -module-cache-path $(BUILD)/module-cache -import-objc-header $(DRIVER)/evc.h \
		$^ -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

$(BUILD)/evc-preview: $(CAPTURE) $(PANEL) $(ARCHIVE) $(UPDATES) $(BUILD)/evc.o
	swiftc -j 4 -O -D PREVIEW -enable-bare-slash-regex -module-cache-path $(BUILD)/module-cache -import-objc-header $(DRIVER)/evc.h \
		$^ "$(LIBUSB)/lib/libusb-1.0.0.dylib" -o $@

test-preview: $(BUILD)/preview-tests $(BUILD)/VHS.icns
	$(BUILD)/preview-tests

.PHONY: test-interface interface-lab test-motion test-quit test-replay test-camera
test-camera: $(BUILD)/interface-tests
	$(BUILD)/interface-tests --test-camera

test-replay: $(BUILD)/interface-tests
	$(BUILD)/interface-tests --test-replay

test-quit: $(BUILD)/interface-tests
	$(BUILD)/interface-tests --test-quit idle
	$(BUILD)/interface-tests --test-quit input-first
	$(BUILD)/interface-tests --test-quit shelf-first
	$(BUILD)/interface-tests --test-quit pending-open
	$(BUILD)/interface-tests --test-quit pending-stop
	$(BUILD)/interface-tests --test-quit recording
	$(BUILD)/interface-tests --test-quit recording-retry
	$(BUILD)/interface-tests --test-quit index-retry
	$(BUILD)/interface-tests --test-quit save-retry
	$(BUILD)/interface-tests --test-quit restart

test-motion: $(BUILD)/interface-tests
	$(BUILD)/interface-tests --motion-proof

.PHONY: test-timeline test-editor
test-editor: test-timeline $(BUILD)/preview-tests
	$(BUILD)/preview-tests --test-editor

test-timeline: $(BUILD)/interface-tests
	$(BUILD)/interface-tests --test-timeline

test-interface: $(BUILD)/interface-tests
	$(BUILD)/interface-tests

interface-lab: $(BUILD)/interface-tests Diagnostics/Info.plist
	mkdir -p "$(BUILD)/Interface Lab.app/Contents/MacOS"
	printf '%s\n' '{ CFBundleName = "Interface Lab"; CFBundleExecutable = "interface-tests"; CFBundleIdentifier = "local.tapeshelf.InterfaceLab"; CFBundlePackageType = "APPL"; }' > "$(BUILD)/Interface Lab.app/Contents/Info.plist"
	plutil -convert xml1 "$(BUILD)/Interface Lab.app/Contents/Info.plist"
	plutil -insert CFBundleShortVersionString -string "$$(plutil -extract CFBundleShortVersionString raw Diagnostics/Info.plist)" "$(BUILD)/Interface Lab.app/Contents/Info.plist"
	cp "$(BUILD)/interface-tests" "$(BUILD)/Interface Lab.app/Contents/MacOS/"
	mkdir -p "$(BUILD)/Interface Lab.app/Contents/Resources"
	cp Artwork/Summer.png Artwork/Studio.png Artwork/Evening.png "$(BUILD)/Interface Lab.app/Contents/Resources/"
	codesign --force --sign - "$(BUILD)/Interface Lab.app"

INTERFACE_SRC := $(CAPTURE) Tests/InterfaceTests.swift Tests/InteractionTests.swift Tests/QuitTests.swift Tests/ReplayTests.swift Tests/Endurance.swift Tests/ConnectionTests.swift Tests/CaptureBackendTests.swift Tests/MotionProof.swift Tests/ScreenProof.swift Tests/EditorHandoffTests.swift Tests/ReviewDeskTests.swift Tests/InterfaceLab.swift Tests/FixtureShelf.swift $(PANEL) $(ARCHIVE) $(BUILD)/evc.o

INTERFACE_SRC += $(UPDATES) Tests/UpdateUITests.swift Tests/CaptureFixture.swift Tests/CameraTests.swift Tests/CameraMovieTests.swift Tests/EditorFixture.swift
.PHONY: test-navigation test-responsiveness test-long-review
test-long-review: $(BUILD)/navigation-tests
	$(BUILD)/navigation-tests --navigation --long-review

test-responsiveness: $(BUILD)/navigation-tests
	$(BUILD)/navigation-tests --navigation --prepare --budget

test-navigation: $(BUILD)/navigation-tests
	$(BUILD)/navigation-tests --navigation
	$(BUILD)/navigation-tests --navigation --prepare

$(BUILD)/navigation-tests: $(INTERFACE_SRC)
	swiftc -j 4 -O -D PREVIEW -D PREVIEW_TEST -enable-bare-slash-regex -module-cache-path $(BUILD)/module-cache -import-objc-header $(DRIVER)/evc.h \
		$^ -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

$(BUILD)/interface-tests: $(INTERFACE_SRC)
	swiftc -j 4 -D PREVIEW -D PREVIEW_TEST -enable-bare-slash-regex -module-cache-path $(BUILD)/module-cache -import-objc-header $(DRIVER)/evc.h \
		$^ -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

$(BUILD)/preview-tests: $(CAPTURE) Diagnostics/PlaybackCheck.swift Tests/PreviewTests.swift Tests/ScreenProof.swift Tests/ArchiveTests.swift Tests/LogTests.swift Tests/JoinPreviewTests.swift Tests/EditorFixture.swift Tests/ChapterExportTests.swift $(PANEL) $(ARCHIVE) $(BUILD)/evc.o
	swiftc -D PREVIEW -D PREVIEW_TEST -module-cache-path $(BUILD)/module-cache -import-objc-header $(DRIVER)/evc.h \
		$^ -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

test: $(BUILD)/signal-tests $(BUILD)/parser-tests $(BUILD)/timing-tests $(BUILD)/clock-tests
	$(BUILD)/signal-tests
	$(BUILD)/parser-tests
	$(BUILD)/timing-tests
	$(BUILD)/clock-tests

# The recorded decoder readings stay on the Mac that collected them.
test-signal-replay: $(BUILD)/signal-tests
	$(BUILD)/signal-tests --replay-local

$(BUILD)/clock-tests: Recorder/Matroska.swift Recorder/AudioLimits.swift Recorder/Session.swift Recorder/Packets.swift Recorder/RecordingFormat.swift Tests/ClockTests.swift
	mkdir -p $(BUILD)
	swiftc -O -module-cache-path $(BUILD)/module-cache $^ -o $@

$(BUILD)/timing-tests: Tests/TimingTests.c $(DRIVER)/evc.c $(DRIVER)/evc.h
	mkdir -p $(BUILD)
	$(CC) -std=c11 -O2 -Wall -Wextra -I"$(LIBUSB)/include/libusb-1.0" $< -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

$(BUILD)/parser-tests: Tests/ParserTests.c $(DRIVER)/evc.c $(DRIVER)/evc.h
	mkdir -p $(BUILD)
	$(CC) -std=c11 -O2 -Wall -Wextra -I"$(LIBUSB)/include/libusb-1.0" $< -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

$(BUILD)/signal-tests: Diagnostics/Signal.swift Tests/SignalTests.swift
	mkdir -p $(BUILD)
	swiftc -module-cache-path $(BUILD)/module-cache $^ -o $@

.PHONY: test-log-reader test-log-duration
# A source checkout can generate the same example with the recorder tests.
ifeq ($(wildcard Examples/SignalLog.zip),)
test-log-reader: test-preview
endif
test-log-reader:
	python3 -B Tests/LogReaderTests.py

test-log-duration: $(BUILD)/log-duration
	$(BUILD)/log-duration

$(BUILD)/log-duration: Recorder/Matroska.swift Recorder/AudioLimits.swift Recorder/Session.swift Recorder/Packets.swift Recorder/RecordingFormat.swift Recorder/CaptureLog.swift Diagnostics/Signal.swift Library/SignalLogBridge.swift Tests/LogDuration.swift
	mkdir -p $(BUILD)
	swiftc -O -module-cache-path $(BUILD)/module-cache $^ -o $@

.PHONY: test-source test-source-soak
test-source: $(BUILD)/source-tests
	$(BUILD)/source-tests

test-source-soak: $(BUILD)/source-tests
	$(BUILD)/source-tests --soak

$(BUILD)/source-tests: $(ARCHIVE) Library/MasterReader.swift Library/MasterSamples.swift Tests/SourceTests.swift
	mkdir -p $(BUILD)
	swiftc -D RECORDER_TEST -j 4 -O -module-cache-path $(BUILD)/module-cache $^ -o $@

.PHONY: test-recorder test-review-export test-mkv test-projects test-permanent-trim test-consolidation test-consolidation-long
test-consolidation: $(BUILD)/consolidation-tests
	$(BUILD)/consolidation-tests

test-consolidation-long: $(BUILD)/consolidation-scale
	$(BUILD)/consolidation-scale --long

CONSOLIDATION_TESTS := $(ARCHIVE) Library/MasterReader.swift Tests/EditorFixture.swift Tests/ConsolidationTests.swift Tests/ConsolidationScale.swift

$(BUILD)/consolidation-scale: $(CONSOLIDATION_TESTS)
	mkdir -p $(BUILD)
	swiftc -j 4 -O -D RECORDER_TEST -module-cache-path $(BUILD)/module-cache $^ -o $@

$(BUILD)/consolidation-tests: $(CONSOLIDATION_TESTS)
	mkdir -p $(BUILD)
	swiftc -j 4 -D RECORDER_TEST -module-cache-path $(BUILD)/module-cache $^ -o $@

test-permanent-trim: $(BUILD)/permanent-trim-tests
	$(BUILD)/permanent-trim-tests

$(BUILD)/permanent-trim-tests: $(ARCHIVE) Tests/EditorFixture.swift Tests/PermanentTrimTests.swift
	mkdir -p $(BUILD)
	swiftc -j 4 -D RECORDER_TEST -module-cache-path $(BUILD)/module-cache $^ -o $@

test-projects: $(BUILD)/recorder-tests
	$(BUILD)/recorder-tests --projects

test-mkv: $(BUILD)/recorder-tests
	$(BUILD)/recorder-tests --mkv

test-review-export: $(BUILD)/recorder-tests
	$(BUILD)/recorder-tests --review-export

test-recorder: $(BUILD)/recorder-tests
	$(BUILD)/recorder-tests

$(BUILD)/recorder-tests: $(ARCHIVE) Tests/RecorderTests.swift Tests/StorageTests.swift Tests/CatalogTests.swift Tests/RestartTests.swift Tests/CutExportTests.swift Tests/TapeActivityTests.swift Tests/ChapterExportTests.swift Tests/TapeScenesTests.swift Tests/TapeScannerTests.swift Tests/TapeEditTests.swift Tests/FullReviewTests.swift Tests/MKVTests.swift Tests/ProjectTests.swift
	mkdir -p $(BUILD)
	swiftc -D RECORDER_TEST -O -module-cache-path $(BUILD)/module-cache $^ -o $@

.PHONY: test-airplay test-airplay-audio test-airplay-samples
test-airplay-audio: $(BUILD)/air-samples
	$(BUILD)/air-samples

test-airplay-samples: $(BUILD)/air-samples
	$(BUILD)/air-samples --replay-local

$(BUILD)/air-samples: Tests/AirSamples.swift Diagnostics/LiveAudio.swift Library/AirMedia.swift Library/AirTiming.swift Library/AirHTTP.swift Library/ArchiveStream.swift Library/MasterReader.swift $(ARCHIVE)
	mkdir -p $(BUILD)
	swiftc -O -D AIR_TEST -module-cache-path $(BUILD)/module-cache $^ -o $@

test-airplay: $(BUILD)/air-tests
	$(BUILD)/air-tests --jitter

$(BUILD)/air-tests: Tests/AirTests.swift Tests/Endurance.swift Library/AirMedia.swift Library/AirTiming.swift Library/AirHTTP.swift $(ARCHIVE)
	mkdir -p $(BUILD)
	swiftc -O -D AIR_TEST -D PREVIEW_STRESS -module-cache-path $(BUILD)/module-cache $^ -o $@

.PHONY: test-endurance test-timer test-compression test-live-chapters
.PHONY: test-ui-load test-combined test-airplay-player test-capture-navigation test-reconnect test-reconnect-soak
test-reconnect-soak: $(BUILD)/preview-stress
	$(BUILD)/preview-stress --reconnect --soak

test-reconnect: $(BUILD)/preview-stress
	$(BUILD)/preview-stress --reconnect

# Repeated real window layouts with a synthetic 125-tape archive, full-rate
# packet intake and FFV1 verification. No foreground window, input driver or TV.
test-capture-navigation: $(BUILD)/preview-stress
	$(BUILD)/preview-stress --navigate

test-ui-load: $(BUILD)/preview-stress
	$(BUILD)/preview-stress

# These tests use macOS media decoding over IPv4 loopback only. No
# physical input, system audio output or AirPlay receiver is required.
test-combined: $(BUILD)/preview-stress
	$(BUILD)/preview-stress --loopback

test-airplay-player: $(BUILD)/air-tests
	$(BUILD)/air-tests --loopback --jitter
	$(BUILD)/air-tests --loopback --wide

$(BUILD)/preview-stress: $(CAPTURE) Tests/Endurance.swift Tests/PreviewStress.swift Tests/CaptureFixture.swift Tests/FixtureShelf.swift Tests/StressNavigation.swift Tests/StressReconnect.swift $(PANEL) $(ARCHIVE) $(BUILD)/evc.o
	swiftc -O -D PREVIEW -D PREVIEW_TEST -D PREVIEW_STRESS -module-cache-path $(BUILD)/module-cache -import-objc-header $(DRIVER)/evc.h \
		$^ -L"$(LIBUSB)/lib" -lusb-1.0 -o $@

test-timer: $(BUILD)/endurance-tests
	$(BUILD)/endurance-tests 12 --timed

test-endurance: $(BUILD)/endurance-tests
	$(BUILD)/endurance-tests 120

test-compression: $(BUILD)/endurance-tests
	$(BUILD)/endurance-tests --compare-compression

test-live-chapters: $(BUILD)/endurance-tests
	$(BUILD)/endurance-tests --compare-chapters

$(BUILD)/endurance-tests: $(ARCHIVE) Tests/Endurance.swift
	mkdir -p $(BUILD)
	swiftc -O -D RECORDER_TEST -module-cache-path $(BUILD)/module-cache $^ -o $@

.PHONY: test-arrivals
test-arrivals: $(BUILD)/arrival-tests
	$(BUILD)/arrival-tests

$(BUILD)/arrival-tests: $(ARCHIVE) Tests/ArrivalTests.swift
	mkdir -p $(BUILD)
	swiftc -O -module-cache-path $(BUILD)/module-cache $^ -o $@

$(BUILD)/VHS.icns: Packaging/Icon.swift
	mkdir -p $(BUILD)
	swiftc -module-cache-path $(BUILD)/module-cache $< -o $(BUILD)/create-icon
	$(BUILD)/create-icon $(BUILD)/VHS.iconset
	iconutil -c icns $(BUILD)/VHS.iconset -o $@

.PHONY: personal-app install-personal backup-personal test-install
install-personal:
	python3 -B Packaging/install-mac.py
	$(MAKE) backup-personal

backup-personal:
	python3 -B Packaging/personal_backup.py

test-install:
	mkdir -p $(BUILD)
	python3 -B Tests/InstallTests.py

.PHONY: dependencies test-release-media
dependencies:
	python3 -B Packaging/dependencies.py

test-release-media: dependencies
	TAPESHELF_TEST_HELPERS="$(CURDIR)/.build/portable/bin" $(MAKE) test-preview test-mkv test-review-export test-airplay

# Keep local preview objects and any alternate libusb build separate.
personal-app: dependencies Diagnostics/Info.plist Packaging/build-mac.sh Packaging/build_info.py $(BUILD)/VHS.icns Artwork/Summer.png Artwork/Studio.png Artwork/Evening.png Artwork/crt_warmup_bloom.wav Artwork/crt_collapse_short.wav
	$(MAKE) -B BUILD=.build/package LIBUSB="$(APP_LIBUSB)" .build/package/evc-preview
	LIBUSB="$(APP_LIBUSB)" sh Packaging/build-mac.sh
