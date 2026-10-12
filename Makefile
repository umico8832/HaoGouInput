.PHONY: build verify package release accept

build:
	python3 work/build_offline.py

verify:
	python3 work/release.py verify

package:
	python3 work/release.py package

release: build verify package

accept:
	python3 work/accept_keyboard.py
