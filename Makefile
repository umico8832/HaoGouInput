.PHONY: build verify package release accept status verify-tools upgrade-plan menu-accept git-setup components verify-adapter core-capsule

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

components:
	python3 work/component_policy.py

verify-adapter:
	python3 work/run_core_adapter_tests.py

core-capsule:
	python3 work/core_capsule.py create

.PHONY: verify-settings verify-popover verify-window verify-phrases verify-statistics verify-device-grade verify-native-network audit-network dev-audit dev-clean
verify-device-grade:
	python3 work/run_device_grade_tests.py

verify-native-network:
	python3 work/run_native_network_tests.py

audit-network:
	python3 work/network_audit.py

verify-statistics:
	python3 work/run_statistics_tests.py

verify-phrases:
	python3 work/run_custom_phrases_tests.py

verify-window:
	python3 work/run_settings_window_tests.py

verify-popover:
	python3 work/run_statistics_popover_tests.py

verify-settings:
	python3 work/run_settings_tests.py

dev-audit:
	python3 work/development_hygiene.py audit

dev-clean:
	python3 work/development_hygiene.py clean
