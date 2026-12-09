# macOS Quick Switch

在 macOS 的打开、保存文件对话框里，按快捷键跳到 Finder 窗口所在的目录，或者搜索目录后直接跳过去。功能类似 Listary 的 Quick Switch，由 Karabiner-Elements 触发。

| 快捷键 | 作用 |
| --- | --- |
| Ctrl+G | 跳到最近激活的 Finder 窗口所在目录 |
| Ctrl+Shift+G 或 Ctrl+Option+G | 弹出目录面板：先列出所有 Finder 窗口的目录，输入关键词后搜索全部目录 |

快捷键只在文件对话框里生效。在其他窗口按下时，程序会把这个快捷键原样转给当前应用，不影响应用自己的功能。

## 快速开始

环境要求：

- macOS，已安装 Xcode Command Line Tools（`xcode-select --install`）。目前只在 macOS 26 上测试过。
- [Karabiner-Elements](https://karabiner-elements.pqrs.org/)。

安装步骤：

1. 下载并编译：

   ```bash
   git clone https://github.com/iwaller/macos-quick-switch.git
   cd macos-quick-switch
   make install
   ```

   `make install` 会编译出 `quick-switch`，并生成指向本目录程序的 Karabiner 规则。

2. 打开 Karabiner-Elements，进入 Complex Modifications，点 Add predefined rule，启用 Quick Switch。
3. 按需配置扫描目录，见“配置”一节。不配置时扫描桌面、文稿、下载。
4. 打开任意应用的保存对话框，按 Ctrl+Shift+G。第一次使用时，系统会请求以下授权，都要允许：
   - 辅助功能：Karabiner-Console-User-Server。
   - 自动化：允许 Karabiner-Console-User-Server 控制 Finder。
   - 文件和文件夹：桌面、文稿、下载。

程序由 Karabiner 启动，系统把授权算在 Karabiner-Console-User-Server 名下，不需要单独给 `quick-switch` 授权。

## 使用

### 目录面板

| 按键 | 作用 |
| --- | --- |
| 输入关键词 | 边输边搜，可以输入中文；多个关键词用空格分开 |
| ↑ ↓ 或 Ctrl+P、Ctrl+N | 移动选择 |
| 回车或双击 | 跳到选中的目录 |
| Esc | 关闭面板 |
| Cmd+R 或 Ctrl+R | 立即全量重扫目录 |

搜索规则：

- 每个关键词都要出现在路径里，不分大小写；最后一个关键词必须出现在目录名里。
- Finder 窗口的目录排在最前面。其余按目录名完全相同、开头相同、包含关键词的顺序排列。同一档里路径短的在前。
- 最多显示 60 条。

### 不生效的应用

Finder、终端、iTerm2、Ghostty 和 JetBrains 系列应用里不启用这些快捷键，以免和它们自己的快捷键冲突。要调整的话，修改 `karabiner/quick-switch.json` 里的 `bundle_identifiers`，再执行 `make karabiner`，然后在 Karabiner 里重新启用规则。

## 配置

扫描范围写在 `~/.config/quick-switch/config.sh`。可以从示例复制一份再改：

```bash
mkdir -p ~/.config/quick-switch
cp config.example.sh ~/.config/quick-switch/config.sh
```

配置文件里有三个数组：

| 变量 | 含义 | 默认值 |
| --- | --- | --- |
| `ROOTS` | 扫描的根目录 | 桌面、文稿、下载 |
| `EXCLUDE_PATHS` | 按完整路径排除的目录，支持通配符 | 无 |
| `EXCLUDE_NAMES` | 按目录名排除，出现在任何位置都跳过 | `.git`、`node_modules`、`build` 等构建目录，以及所有隐藏目录和 `.app` |

改完配置不需要重新编译。下次打开面板时，程序发现配置变了，会自动全量重建索引。

## 工作原理

- **判断文件对话框**：通过辅助功能接口检查当前窗口的控件结构，和系统语言无关。
- **跳转**：模拟 Cmd+Shift+G 打开系统的“前往文件夹”，把路径直接写进输入框后回车。写入失败时，改用剪贴板粘贴，粘贴完把剪贴板恢复原样。
- **Finder 目录**：一次 AppleScript 调用取出所有 Finder 窗口的路径，约 50 毫秒。
- **目录索引**：第一次全量扫描，3 万个目录约 2～5 秒。之后每次打开面板，通过 FSEvents 只处理变动过的目录，一般不到 0.2 秒。
- **后台更新**：索引在独立的后台进程里更新，面板直接用已有索引，约 0.2 秒弹出。超过 24 小时，或者很久没用导致变动太多时，改为全量扫描。

## 文件位置

执行 `./quick-switch paths` 可以查看下面这些路径。

| 文件 | 位置 |
| --- | --- |
| 配置 | `~/.config/quick-switch/config.sh` |
| 索引 | `~/Library/Caches/quick-switch/`，可以随时删除，下次会自动重建 |
| 日志 | `~/Library/Logs/quick-switch.log` |

项目文件：

| 文件 | 作用 |
| --- | --- |
| `quick-switch.swift` | 主程序源码 |
| `quick-switch-search.sh` | 列目录和命令行搜索，扫描规则的默认值写在这里 |
| `config.example.sh` | 配置示例 |
| `karabiner/quick-switch.json` | Karabiner 规则模板，`make karabiner` 会把程序路径填进去 |
| `Makefile` | `make` 编译，`make install` 编译并生成 Karabiner 规则 |

## 常见问题

### 按快捷键没有反应

1. 看日志 `~/Library/Logs/quick-switch.log` 最后几行。没有新记录，说明 Karabiner 没有调用程序，检查规则是否启用。
2. 日志里 `dialog=false`，说明当前窗口没有被识别为文件对话框。
3. 日志里 `trusted=false`，说明缺少辅助功能授权。到“系统设置 → 隐私与安全性 → 辅助功能”里打开 Karabiner-Console-User-Server。

### 搜不到桌面、文稿、下载里的目录

这三个目录受系统保护，要允许 Karabiner-Console-User-Server 访问。允许后，在面板里按 Cmd+R 重扫。

不要在终端里执行 `quick-switch index --full`。除非这个终端也有这三个目录的访问权限，否则扫出来的索引会缺少它们。

### 改了源码不生效

Karabiner 运行的是编译出来的 `quick-switch`，改完 `quick-switch.swift` 要执行 `make`。重新编译后第一次运行会慢约半秒，因为系统要先检查这个新程序。

## 许可证

MIT
