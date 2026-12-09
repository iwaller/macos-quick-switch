# Quick Switch 配置示例。复制到 ~/.config/quick-switch/config.sh 后按需修改。
# 本文件由 quick-switch-search.sh 用 bash source 读入，下面三个数组会覆盖默认值。
# 改完后下次唤起面板时会自动全量重建索引。

# 扫描的根目录
ROOTS=("$HOME/Desktop" "$HOME/Documents" "$HOME/Downloads" "$HOME/Developer")

# 按完整路径排除（支持 find -path 的通配符），整个子树都不扫描
EXCLUDE_PATHS=("$HOME/Developer/vendor" "$HOME/Developer/sdk-*")

# 按目录名排除（支持 find -name 的通配符），任意位置出现都跳过
EXCLUDE_NAMES=(.git node_modules target build dist out .idea .venv venv __pycache__ '*.app' '.*')

# 在默认排除基础上追加，可以这样写：
# EXCLUDE_NAMES+=(src vendor)
