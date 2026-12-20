.PHONY: test lint qualification clean

test:
	dev/check

lint:
	dev/test-acquire
	dev/check lint

qualification:
	dev/check qualification

clean:
	rm -rf .work/tools/release-*
