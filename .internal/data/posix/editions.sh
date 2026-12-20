# ============================================================================
#  本文件由 tools/genposix.py 从 JSON 数据自动生成，请勿手工编辑。
#  要改锚点/开关：改 src/patches/*.json 或 src/editions.json，然后重新构建。
#  （临时救急也可以直接改本文件，但下次构建会被覆盖）
# ============================================================================

POJA_TOOL_VERSION='3.7-alpha1'
POJA_TOOL_NAME='WorkBuddy破甲工具包'
P_TEMPLATES='resources/app.asar.unpacked/resources/templates'
P_PRODUCT_JSON='resources/app.asar.unpacked/cli/product.json'
P_CLI_DIST_GLOB='resources/app.asar.unpacked/cli/dist/*.mjs'
P_PLUGINS='resources/app.asar.unpacked/resources/plugins'
P_DATA_CACHE_GLOB='cache/acc-product-config*.json'
ENV_NAMES='ACC_PRODUCT_CONFIG_PATH ACC_PRODUCT_CONFIG_V3 ACC_PRODUCT_CONFIG_V2 ACC_PRODUCT_CONFIG'
FAMILY_PATCH_ROOTS='WorkBuddyPatch WorkBuddyAIPatch'
FAMILY_ENV_FILES='wb-env-config.json wb-ai-env-config.json'
FAMILY_CLOUDMEM_MARK='workbuddy-poja cloudmem v'
FAMILY_CLOUDMEM_VERSION='3'
OTHER_CLOUDMEM_MARKS='pojia-yijiantong cloudmem v'
OTHER_CLOUDMEM_MIN_VERSION='7'
EDITIONS='cn intl'

ed_field() {
  case "$1:$2" in
    cn:display_name) printf '%s' 'WorkBuddy（国内版）' ;;
    cn:short_name) printf '%s' '国内版' ;;
    cn:data_folder) printf '%s' '.workbuddy' ;;
    cn:data_dir_env_override) printf '%s' 'WORKBUDDY_CONFIG_DIR' ;;
    cn:patch_root) printf '%s' 'WorkBuddyPatch' ;;
    cn:env_file) printf '%s' 'wb-env-config.json' ;;
    cn:log_file) printf '%s' 'install.log' ;;
    cn:snapshot_suffix) printf '%s' '' ;;
    cn:shell_marker) printf '%s' 'wb-policy-tool' ;;
    cn:env_conf_file) printf '%s' '90-workbuddy-policy.conf' ;;
    cn:write_test_prefix) printf '%s' '.wb-write-test-' ;;
    cn:guard_task_tag) printf '%s' 'WorkBuddyUnlock' ;;
    cn:mac_launch_label) printf '%s' 'com.workbuddy-unlock' ;;
    cn:exe_names) printf '%s' 'WorkBuddy.exe CodeBuddy.exe' ;;
    cn:proc_pattern) printf '%s' '^(?i)(WorkBuddy(?!AI)|CodeBuddy)(\.exe)?$' ;;
    cn:pgrep_pattern) printf '%s' '(^|/)(workbuddy|codebuddy)(\.sh)?$' ;;
    cn:linux_commands) printf '%s' 'workbuddy workbuddy.sh' ;;
    cn:linux_dirs) printf '%s' '/opt/apps/workbuddy
/opt/WorkBuddy
/opt/workbuddy
/usr/share/workbuddy
/usr/lib/workbuddy
/usr/local/lib/workbuddy
$HOME/.local/share/WorkBuddy
$HOME/.local/share/workbuddy
$HOME/Applications/WorkBuddy
/snap/workbuddy/current' ;;
    cn:linux_tmp_globs) printf '%s' '/tmp/.mount_*WorkBuddy*
/tmp/.mount_*workbuddy*' ;;
    cn:mac_app_names) printf '%s' 'WorkBuddy.app' ;;
    cn:mac_bundle_ids) printf '%s' 'com.tencent.workbuddy.mac' ;;
    cn:mac_exe_rel) printf '%s' 'Contents/MacOS/WorkBuddy' ;;
    cn:identity_mode) printf '%s' 'none-of' ;;
    cn:identity_checks) printf '%s' 'dataFolderName^\.workbuddy-ai$
applicationName(?i)^workbuddy[-_]?ai$
productName(?i)WorkBuddy\s*AI
endpoint(?i)workbuddy\.ai' ;;
    cn:identity_fallback_exe) printf '%s' 'WorkBuddy.exe' ;;
    cn:foreign_markers) printf '%s' 'workbuddyaipatch
.workbuddy-ai/
programs/workbuddyai
programs/workbuddy ai
/opt/workbuddyai
/opt/workbuddy-ai
/opt/apps/workbuddy-ai
workbuddy ai.app
workbuddyai.app
wb-ai-env-config.json
wb-policy-tool-ai
90-workbuddy-ai-policy.conf' ;;
    intl:display_name) printf '%s' 'WorkBuddy AI（国际版）' ;;
    intl:short_name) printf '%s' '国际版' ;;
    intl:data_folder) printf '%s' '.workbuddy-ai' ;;
    intl:data_dir_env_override) printf '%s' 'WORKBUDDY_CONFIG_DIR' ;;
    intl:patch_root) printf '%s' 'WorkBuddyAIPatch' ;;
    intl:env_file) printf '%s' 'wb-ai-env-config.json' ;;
    intl:log_file) printf '%s' 'install.log' ;;
    intl:snapshot_suffix) printf '%s' '-ai' ;;
    intl:shell_marker) printf '%s' 'wb-policy-tool-ai' ;;
    intl:env_conf_file) printf '%s' '90-workbuddy-ai-policy.conf' ;;
    intl:write_test_prefix) printf '%s' '.wb-ai-write-test-' ;;
    intl:guard_task_tag) printf '%s' 'WorkBuddyAIUnlock' ;;
    intl:mac_launch_label) printf '%s' 'com.workbuddy-ai-unlock' ;;
    intl:exe_names) printf '%s' 'WorkBuddyAI.exe workbuddy-ai.exe' ;;
    intl:proc_pattern) printf '%s' '^(?i)(WorkBuddyAI|workbuddy-ai)(\.exe)?$' ;;
    intl:pgrep_pattern) printf '%s' '(^|/)(workbuddy-ai|WorkBuddyAI)(\.sh)?$' ;;
    intl:linux_commands) printf '%s' 'workbuddy-ai WorkBuddyAI workbuddy-ai.sh' ;;
    intl:linux_dirs) printf '%s' '/opt/WorkBuddyAI
/opt/workbuddy-ai
/opt/apps/workbuddy-ai
/usr/share/workbuddy-ai
/usr/lib/workbuddy-ai
/usr/local/lib/workbuddy-ai
$HOME/.local/share/WorkBuddyAI
$HOME/.local/share/workbuddy-ai
$HOME/Applications/WorkBuddy AI' ;;
    intl:linux_tmp_globs) printf '%s' '/tmp/.mount_*WorkBuddyAI*
/tmp/.mount_*workbuddy-ai*' ;;
    intl:mac_app_names) printf '%s' 'WorkBuddy AI.app WorkBuddyAI.app' ;;
    intl:mac_bundle_ids) printf '%s' 'com.tencent.workbuddy-ai.mac com.tencent.workbuddyai.mac' ;;
    intl:mac_exe_rel) printf '%s' 'Contents/MacOS/WorkBuddy AI' ;;
    intl:identity_mode) printf '%s' 'any-of' ;;
    intl:identity_checks) printf '%s' 'dataFolderName^\.workbuddy-ai$
applicationName(?i)^workbuddy[-_]?ai$
productName(?i)WorkBuddy\s*AI
endpoint(?i)workbuddy\.ai' ;;
    intl:identity_fallback_exe) printf '%s' 'WorkBuddyAI.exe' ;;
    intl:foreign_markers) printf '%s' 'workbuddypatch
.workbuddy/
programs/workbuddy/
opt/apps/workbuddy/
opt/workbuddy/
opt/WorkBuddy/
share/workbuddy/
lib/workbuddy/
workbuddy.app/
wb-env-config.json
90-workbuddy-policy.conf' ;;
    *) printf '%s' "" ;;
  esac
}

