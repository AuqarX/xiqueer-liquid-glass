SDK ?= $(shell xcrun --sdk iphoneos --show-sdk-path)
CC ?= clang

XiqueerLiquidGlass.dylib: src/XiqueerLiquidGlass.m
	$(CC) -arch arm64 -isysroot $(SDK) -miphoneos-version-min=15.0 \
		-fobjc-arc -dynamiclib \
		-install_name @executable_path/Frameworks/XiqueerLiquidGlass.dylib \
		-framework Foundation -framework UIKit -framework QuartzCore \
		-framework CoreGraphics -framework CoreFoundation \
		-o $@ $<

clean:
	rm -f XiqueerLiquidGlass.dylib
