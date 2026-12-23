.PHONY: test lint qualification clean

test:
	bin=$$(dev/acquire) && export PATH="$$bin:$$PATH" XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off && \
	mkdir -p .work/logs && export BPOX_LOGS="$$PWD/.work/logs" && \
	case $$(uname -s) in \
	  Darwin) sandbox-exec -f dev/loopback.sb xsh "$$bin/buildlib/buildlib.xsh" check dev --json ;; \
	  Linux) docker run --rm --network none -v "$$PWD:/repo:ro" -v "$$bin:/tools:ro" -v "$$BPOX_LOGS:/logs" -w /repo \
	    -e PATH=/tools:/usr/bin:/bin -e XSH_MODULE_PATH -e XSH_PREPARED_CACHE -e BPOX_LOGS=/logs \
	    alpine@sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc \
	    xsh /tools/buildlib/buildlib.xsh check dev --json ;; \
	  *) exit 2 ;; \
	esac

lint:
	dev/test-acquire
	dev/check lint

qualification:
	dev/check qualification

clean:
	rm -rf .work/tools/release-*
