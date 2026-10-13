.PHONY: build verify package release accept status verify-tools upgrade-plan menu-accept git-setup

build:
	python3 work/build_offline.py

verify:
	python3 work/release.py verify

package:
	python3 work/release.py package

release: build verify package

accept:
	python3 work/accept_keyboard.py

status:
	python3 work/status.py

verify-tools:
	python3 work/tooling_regressions.py
	xcrun clang -arch arm64 -fobjc-arc -framework AppKit -framework Carbon work/developer_window_probe.m -o work/build/developer-window-probe
	work/build/developer-window-probe

upgrade-plan:
	python3 work/app_update.py plan

menu-accept:
	python3 work/run_menu_launch_tests.py

git-setup:
	python3 work/check_commit_message.py --install
