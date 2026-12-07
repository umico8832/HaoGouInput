.PHONY: build verify package release accept status verify-tools upgrade-plan menu-accept git-setup components verify-adapter core-capsule

DEV_RUN = python3 work/development_hygiene.py run --

build:
	$(DEV_RUN) python3 work/build_offline.py

verify:
	$(DEV_RUN) python3 work/release.py verify

package:
	$(DEV_RUN) python3 work/release.py package

release:
	$(MAKE) build
	$(MAKE) verify
	$(MAKE) package

accept:
	$(DEV_RUN) python3 work/accept_keyboard.py $(if $(SESSION),--session "$(SESSION)")

status:
	python3 work/status.py

verify-tools:
	python3 work/tooling_regressions.py
	xcrun clang -arch arm64 -fobjc-arc -framework AppKit -framework Carbon work/developer_window_probe.m -o work/build/developer-window-probe
	work/build/developer-window-probe
	python3 work/development_hygiene.py clean

upgrade-plan:
	python3 work/app_update.py plan

.PHONY: upgrade rollback
upgrade:
	$(DEV_RUN) python3 work/app_update.py apply

rollback:
	$(DEV_RUN) python3 work/app_update.py rollback --backup "$(BACKUP)"

menu-accept:
	$(DEV_RUN) python3 work/run_menu_launch_tests.py

git-setup:
	python3 work/check_commit_message.py --install

components:
	python3 work/component_policy.py

verify-adapter:
	$(DEV_RUN) python3 work/run_core_adapter_tests.py

core-capsule:
	python3 work/core_capsule.py create

.PHONY: verify-settings verify-popover verify-window verify-phrases verify-statistics verify-device-grade verify-native-network audit-network dev-audit dev-clean
verify-device-grade:
	$(DEV_RUN) python3 work/run_device_grade_tests.py

verify-native-network:
	$(DEV_RUN) python3 work/run_native_network_tests.py

audit-network:
	python3 work/network_audit.py

verify-statistics:
	$(DEV_RUN) python3 work/run_statistics_tests.py

verify-phrases:
	$(DEV_RUN) python3 work/run_custom_phrases_tests.py

SETTINGS_UI ?= both

verify-window:
	$(DEV_RUN) python3 work/run_settings_window_tests.py --interface $(SETTINGS_UI)

.PHONY: verify-navigation
verify-navigation:
	$(DEV_RUN) python3 work/run_settings_navigation_tests.py --interface $(SETTINGS_UI)

.PHONY: verify-dictionary-import
verify-dictionary-import:
	$(DEV_RUN) python3 work/run_dictionary_import_tests.py

.PHONY: verify-backup
verify-backup:
	$(DEV_RUN) python3 work/run_backup_tests.py

verify-popover:
	$(DEV_RUN) python3 work/run_statistics_popover_tests.py

verify-settings:
	$(DEV_RUN) python3 work/run_settings_tests.py

.PHONY: verify-settings-ui
verify-settings-ui:
	$(DEV_RUN) python3 work/run_settings_ui_bridge_tests.py

dev-audit:
	python3 work/development_hygiene.py audit

dev-clean:
	python3 work/development_hygiene.py clean

.PHONY: verify-input-guard source-package verify-delivery
verify-input-guard:
	PYTHONDONTWRITEBYTECODE=1 $(DEV_RUN) python3 work/run_input_source_guard_tests.py

.PHONY: accept-input-guard
accept-input-guard:
	PYTHONDONTWRITEBYTECODE=1 $(DEV_RUN) python3 work/run_input_source_guard_frontend.py $(if $(SESSION),--session "$(SESSION)") $(if $(filter 1,$(PENDING_ONLY)),--pending-only) $(if $(filter 1,$(MANUAL)),--manual)

source-package:
	$(DEV_RUN) python3 work/source_bundle.py create --output outputs/HaoGouInput-source.tar.gz

verify-delivery:
	cd work && python3 development_hygiene.py run -- python3 -B -m unittest -v delivery_regressions test_dictionary_guard_harness test_development_hygiene test_single_installation

.PHONY: check-docs
check-docs:
	python3 work/check_docs.py

.PHONY: installer-package verify-installer
installer-package:
	python3 -B work/first_install.py build

verify-installer:
	cd work && python3 -B -m unittest -v test_first_install
