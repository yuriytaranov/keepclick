.PHONY: all build debug test app dmg clean

all: app

build:
	swift build -c release --arch arm64

debug:
	swift build -c debug --arch arm64

test:
	swift test

app:
	chmod +x Scripts/build-app.sh
	./Scripts/build-app.sh release

dmg: app

clean:
	swift package clean
	rm -rf build
