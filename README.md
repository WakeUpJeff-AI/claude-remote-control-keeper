# RC Keeper

Mac 菜单栏小工具：**Claude 桌面 App 重启以后，自动把置顶的 Claude Code session 的 Remote Control 重新打开。**

开源免费，不联网，不收集任何数据，不消耗 Claude 用量。两个 Swift 文件，没有第三方依赖。

这是个人做的非官方工具，和 Anthropic 没有关系。

![菜单示意图](assets/menu.png)

## 它解决什么问题

- Claude 桌面 App 一重启（最常见的是它自己自动更新），所有 Claude Code session 的 Remote Control 开关都会关掉。
- 你人在外面，想用手机接着跟某个 session 说话，发现连不上了。
- 只能回到电脑前，把 session 一个个点开，再把开关一个个打开。

RC Keeper 待在菜单栏里等 Claude 重启。重启后它替你把这些开关点回去。

## 装之前先看这几条

这个工具的做法比较"土"，有些事要先讲清楚。

1. **它是替你点 Claude 的界面。** Claude 没有提供"重启后恢复 Remote Control"的正式接口，所以它用 macOS 的「辅助功能」找到 Claude 窗口里的 Remote Control 开关，然后按一下。因此必须给它「辅助功能」权限。这个权限很大：有了它的程序可以读取和点击你电脑上任何 App 的界面。RC Keeper 只用它读 Claude 窗口里的控件、按那一个开关，以及打开和收起放开关的侧边面板。代码不长，可以先看再装。
2. **Claude 一改界面，它就可能失效。** 它靠开关的名字（"Remote Control"）和所在面板的名字来找。Claude 更新后这些名字或位置变了，它就找不到了。这种事已经发生过一次。失效时菜单栏图标会带一道斜线，菜单里会写原因。
3. **它确认能用的 Claude 版本很少。** 见下面的「在哪些版本上确认过」。
4. **它只管置顶的 session，而且会把所有置顶的都打开。** 它不记得重启前哪个是开的、哪个是关的。只要 session 置顶着、没有归档，重启后它就会把 Remote Control 打开，包括你之前手动关掉的那些。不想让某个 session 被远程访问，就不要置顶它。
5. **打开 Remote Control 是有安全含义的。** 打开以后，这个 session 可以从登录了你 Claude 账号的其他设备（手机 App、网页）上看到并继续操作。Claude Code 的 session 能在你的 Mac 上读写文件、运行命令。也就是说，能用你 Claude 账号的人，或者拿到你没锁屏的手机的人，可以通过这些 session 操作你的电脑。RC Keeper 让这种状态在每次重启后自动回来，装之前请确认这是你想要的。
6. **Mac 锁着屏时它做不了。** 锁屏时 macOS 不让任何程序看到或点击别的 App 的窗口。它会记下"欠一次"，等你解锁后自动补做。
7. **恢复的时候 Claude 窗口会自己跳。** 它要让 Claude 依次切到每个置顶的 session 才能按到开关，每个大约 3 秒，做完切回原来那个。如果你正在 Claude 里打字，它会先等你停手。

## 在哪些版本上确认过

下面是作者在自己的 Mac 上实际确认的（Apple 芯片，macOS 27，英文界面的 Claude）：

| 日期 | Claude 桌面 App 版本 | 确认了什么 |
|---|---|---|
| 2026-11-25 | 6.28899 | 退出并重开 Claude，7 个置顶 session 自动恢复 7/7（其中 1 个第一次没找到开关，20 秒后重试成功），约 1 分半完成 |
| 2026-11-26 | 7.37095 | 手动点「现在恢复一次」，7/7 |

要说明的是：

- 上面确认的是作者自己用的版本。公开版在它的基础上清理过代码，并且重写了"怎么发现 Claude 退出和启动"这一部分（为了平时完全不占资源）。**改完以后没有在真的 Claude 上跑过**，只用一个替身 App 测过这部分逻辑，见「怎么测的」。
- 7.37095 那次是 Claude 自动更新。当时自动恢复没有触发（系统没有通知"Claude 启动了"），作者手动点了一次才恢复。之后加了补救办法：Claude 退出后的 5 分钟内自己再看几次。这个补救办法在作者写下记录时还没有经过一次真的自动更新来验证。
- 比这更新的 Claude 版本没有确认记录。Claude 更新很快，你装的版本很可能比表里的新。装好后请先点一次「现在恢复一次」，看它在你的版本上能不能找到开关。

## 它做什么

- **自动恢复**：Claude 启动约 12 秒后开始，每个置顶 session 约 3 秒。开关已经开着的不碰，读不到开关状态时不按。
- **没成功的会重试**：4 次，间隔 20 秒、1 分钟、3 分钟、10 分钟。还不行就放弃，在菜单里写明原因。
- **按完会核对**：对照 Claude 自己的日志，确认连上的是这个 session，不是别的。
- **不消耗用量**：全程不调用 Claude 模型，做的只是替你点一下开关。
- **平时不占资源**：Claude 正常运行时，它只挂着一个"Claude 进程退出时叫我"的系统通知，没有定时器，不轮询。数字见「资源占用」。
- **菜单里看得到结果**：每个置顶 session 一行，开了、本来就开着、跳过、没成功（带原因）。
- 菜单语言跟随系统，中文系统显示中文，其他显示英文。

## 需要什么

- macOS 13 或更高。Apple 芯片和 Intel 都能编译；实际只在 Apple 芯片、macOS 27 上用过。
- Claude 桌面 App，并且你的账号里 Claude Code session 有 Remote Control 这个开关。
- 自己编译的话，需要苹果的命令行工具（`xcode-select --install`，不用装完整的 Xcode）。

## 安装

三种办法，选一种。不管哪种，装完都要你自己去系统设置里打开一次「辅助功能」权限，见下一节。

### 办法一：让 AI 帮你装（最省事）

把下面这句话贴给 Claude Code、Codex 或别的能操作终端的 AI：

```text
帮我安装这个 Mac 小工具：https://github.com/WakeUpJeff-AI/claude-remote-control-keeper 。先读它的 README，尤其是「装之前先看这几条」，把要点告诉我。我同意后再克隆仓库、运行 ./install.sh，然后告诉我怎么去系统设置里给它「辅助功能」权限。
```

「辅助功能」权限 AI 替你点不了，要你自己打开。

### 办法二：自己编译（一条命令）

在自己电脑上编出来的 App 不会被系统拦。打开「终端」，贴这一行：

```bash
git clone https://github.com/WakeUpJeff-AI/claude-remote-control-keeper.git && cd claude-remote-control-keeper && ./install.sh
```

它会编译、装到 `~/Applications`（你的个人「应用程序」文件夹）、启动，并加到「登录时打开」。不想让它开机自启，用 `NO_LOGIN_ITEM=1 ./install.sh`。

如果提示找不到 `swiftc` 或 `git`，先运行一次 `xcode-select --install`，装好苹果的命令行工具再试。

### 办法三：下载现成的安装包

1. 到本仓库的 [Releases](https://github.com/WakeUpJeff-AI/claude-remote-control-keeper/releases) 页面下载 `RC-Keeper.zip`。
2. 解压，把 `RC Keeper.app` 拖进「应用程序」。
3. 第一次打开会被系统拦住，因为这个 App 没有花钱买苹果的开发者签名。放行办法：
   - 双击打开，看到"无法打开"的提示后点「完成」。
   - 打开「系统设置」→「隐私与安全性」，往下滑，找到关于 RC Keeper 的提示，点「仍要打开」。
   - 再确认一次。以后就不会再问了。

   熟悉终端的话也可以用一条命令放行：

   ```bash
   xattr -dr com.apple.quarantine "/Applications/RC Keeper.app"
   ```
4. 打开后点菜单栏的天线图标，勾上「登录时自动启动」。

这个工具要的权限比较大。不放心的话用办法二：代码在 `Sources/` 里的两个文件，可以先看再编。

## 打开「辅助功能」权限

1. 第一次启动时系统会弹出提示，点「打开系统设置」。没看到弹窗的话，点菜单栏的天线图标 →「授予『辅助功能』权限…」。
2. 在「系统设置」→「隐私与安全性」→「辅助功能」的列表里，把 **RC Keeper** 的开关打开。可能要输电脑密码。
3. 几秒后，菜单栏天线图标上的斜线会消失。没消失就点一下图标，它会重新检查。

列表里没有 RC Keeper 的话：点列表下面的「+」，按 `Cmd + Shift + G`，输入 `~/Applications`，选 RC Keeper。

**每次重新编译或升级后，都要重新授权一次。** 这个 App 没有苹果的开发者签名，系统会把新编出来的版本当成另一个程序，旧的授权不算数。`install.sh` 会先清掉 RC Keeper 自己那条旧的授权记录，所以重装后系统会再弹一次提示。如果列表里开关明明开着、图标却还带斜线，就是遇到了这种情况：在列表里选中 RC Keeper，点「−」删掉，再按上面的步骤加回来。

## 怎么用

1. 在 Claude 里，把想一直能从手机连上的 Claude Code session **置顶**。
2. 点菜单栏的天线图标 →「现在恢复一次」，看一遍它在你的 Claude 版本上能不能用。Claude 窗口会依次切过每个置顶的 session，这是正常的。
3. 之后就不用管了。Claude 每次重启，它会自己做一遍。

菜单里的东西：

- 第一行：它现在在做什么，或者在等什么。第二行：上次恢复的时间和结果。
- 置顶的 session 列表：每个带一个状态。点一下会在 Claude 里打开它。
- 「只重试没成功的 N 个」：有没成功的才会出现。
- 「现在恢复一次」：手动做一遍。
- 「暂停自动恢复」：暂时不想让它动。
- 「登录时自动启动」。
- 「更多」：Mac 重启并登录后顺便打开 Claude、打开日志、显示设置文件夹、导出诊断信息、项目主页、版本号。

图标的意思：天线 = 正常；转圈 = 正在恢复；天线带斜线 = 没有权限，或者上次有没成功的，或者已暂停。

## 常见问题

**图标一直带斜线。**
点开菜单看第一行。写着"需要辅助功能权限"就按上面那一节重新授权。写着"已暂停"就把「暂停自动恢复」的勾去掉。都不是的话，是上次恢复有没成功的，列表里会写是哪个、为什么。

**某个 session 写着"界面上没有 Remote Control 开关"。**
常见原因：这个 session 开在单独的小窗口里；有对话框挡着；Claude 还没加载完。先点「只重试没成功的」。开在单独窗口里的 session 恢复不可靠，作者试过，时灵时不灵，建议放回主窗口。

**Claude 更新以后，全部都找不到开关了。**
多半是 Claude 改了界面。可以这样自救：

1. 在 Claude 里随便打开一个 session，让 Remote Control 开关出现在屏幕上。
2. 天线图标 →「更多」→「导出诊断信息」。它只读不点，会生成一个文本文件，列出 Claude 窗口里所有按钮和开关的名字。
3. 在里面找到 Remote Control 那个开关现在叫什么，以及打开侧边面板的那个按钮叫什么。
4. 把新名字写进设置文件（见下一节的 `switchLabels` 和 `railLabels`），不用重新编译。

也欢迎提 issue。贴诊断文件之前先看一眼：里面会有你的 session 标题。

**我的 Claude 是中文或其他语言的界面。**
作者只在英文界面上确认过。别的语言下开关的名字可能不一样，按上一条的办法查出名字，加到 `switchLabels` 里。

**Mac 锁着屏的时候 Claude 重启了怎么办？**
它会等。你解锁后几秒，它自动补做。想在人不在的时候也能恢复，只有两个办法，各有代价：远程连上这台 Mac 解锁一次（屏幕共享之类）；或者让这台 Mac 不锁屏（能碰到这台电脑的人就都能用它）。

**Mac 整台重启了呢？**
要先有人登录。登录后如果 Claude 没有自己打开，就没有东西可恢复。可以在「更多」里勾上「Mac 重启登录后，顺便打开 Claude」。

**Claude 没重启，但 Remote Control 自己断了。**
它不管这种情况。它只在 Claude 启动后做一次。

**它会不会偷偷联网、收集数据？**
不会。它没有任何收发数据的代码，只会问系统"现在有没有网络"（Mac 刚开机时等网络连上再开始）。它读三样东西：Claude 存在本机的 session 文件（看哪些是置顶的、叫什么）、Claude 自己日志的最后一小段（核对有没有切到、有没有连对）、Claude 窗口里的控件。它写两样东西：自己的日志和几个开关状态。日志在你自己电脑上，里面会有 session 的标题，超过 200 KB 自动清空重来。

**它会消耗 Claude 的用量吗？**
不会。它不调用模型，不发消息，只点开关。

**有同时能开多少个 Remote Control 的限制吗？**
这是 Claude 自己的限制，和这个工具无关。作者当时看到的上限是 32 个。

## 设置文件（可选）

不建也能用。需要调整时，新建这个文件：

```text
~/Library/Application Support/io.github.wakeupjeff-ai.rc-keeper/config.json
```

（菜单 →「更多」→「在访达中显示设置文件夹」可以直接打开这个文件夹。）改完不用重启，下次恢复时生效。

```json
{
  "launchDelay": 12,
  "retryDelays": [20, 60, 180, 600],
  "switchLabels": ["remote control", "远程控制"],
  "railLabels": ["activity panel", "活动面板", "session rail", "session details", "会话详情"]
}
```

| 名字 | 意思 | 默认 |
|---|---|---|
| `launchDelay` | Claude 启动后等几秒再开始 | 12 |
| `readyWait` | 最多等几秒让 Claude 的窗口出现 | 45 |
| `networkWait` | Mac 刚开机时最多等几秒网络 | 60 |
| `quietWait` | 你正在 Claude 里打字时，最多等你几秒 | 90 |
| `settle` | 切到一个 session 后等几秒再找开关 | 2.5 |
| `focusWait` | 最多等几秒让 Claude 切过去 | 8 |
| `verifyWait` | 按下开关后最多等几秒让它变成开启 | 12 |
| `retryDelays` | 每轮重试前等几秒 | 20、60、180、600 |
| `switchLabels` | Remote Control 开关的名字（小写） | 见上 |
| `railLabels` | 打开侧边面板的那个按钮的名字（小写） | 见上 |
| `popoutLabels` | 只有单独小窗口里才有的按钮名字，用来区分主窗口 | keep window on top |
| `onFailureCommand` | 恢复失败时运行的命令，见下 | 不运行 |

默认值里的中文名字（"远程控制"等）是按字面猜的，没有在中文界面上确认过。

### 恢复失败时通知你（可选，默认关闭）

人不在电脑前时，恢复失败了你是不知道的。可以让 RC Keeper 在失败时运行一个你自己的脚本，由脚本用你喜欢的方式通知你（发推送、发邮件都行）。脚本要你自己写，RC Keeper 不带任何通知服务。

```json
{ "onFailureCommand": ["/path/to/your/notify.sh"] }
```

RC Keeper 会把一句说明文字作为最后一个参数传给它，比如"Claude 重启后有 2 个置顶 session 没能恢复 Remote Control：……"。在三种情况下会运行：自动恢复并重试完以后仍有没成功的；Claude 重启时 Mac 锁着屏；没有「辅助功能」权限。手动点的恢复不会触发。

注意两点：这行设置等于让 RC Keeper 替你运行一个程序，路径要写你自己信得过的；这个功能作者自己没有在真实的失败场景里长期用过，只验证过命令能被正确调用、文字能完整传到。

## 卸载

```bash
./uninstall.sh
```

它会取消登录时启动、退出并删除 App、清掉它的「辅助功能」授权记录、设置和日志。它不会动 Claude 的任何东西。

没有仓库文件的话，手动做：菜单里去掉「登录时自动启动」的勾，退出 RC Keeper，把 `RC Keeper.app` 拖进废纸篓，再到「系统设置」→「隐私与安全性」→「辅助功能」里把它那一条删掉。

## 它是怎么工作的

1. **等。** Claude 在运行时，它向系统登记"这个进程退出时通知我"，然后什么都不做。Claude 没在运行时，它改为等系统的"有 App 启动了"通知。
2. **Claude 启动后**，等它的窗口和按钮出现（Mac 刚开机的话先等网络）。你正在 Claude 里打字的话，等你停手。
3. **对每个置顶的 session**：
   - 用 `claude://` 链接让 Claude 切到它，并从 Claude 的 session 文件或日志确认真的切过去了。没切过去就不往下做，免得按到别的 session 的开关。
   - 通过「辅助功能」在窗口里找 Remote Control 开关。找不到就先把放开关的侧边面板打开，用完再收回去。
   - 开关是关的才按，按完等它变成开启，再对照 Claude 的日志确认连上的是这个 session。
   - 从手机发起的 session 没有开关（它一直是开的），会标成"不用处理"。
4. **全部做完**，让 Claude 回到原来显示的那个 session。没成功的按间隔重试。

哪些 session 是置顶的，是从 Claude 存在本机的 session 文件里读的（`~/Library/Application Support/Claude/claude-code-sessions/`）。这些文件的格式是 Claude 内部的，没有公开文档，也可能随更新变化。

### 资源占用

- 用替身 App 实测公开版（方法见下）：两种空闲状态各测 5 分钟，Claude（替身）在运行时它被唤醒 0 次，没在运行时 1 次，CPU 时间没有增加。内存约 15 MB。测的时候电脑没人用、屏幕锁着。有人在用电脑时，系统会顺带唤醒所有菜单栏图标，这一部分没有测，也不是这个程序能省掉的。
- 只在 Claude 刚启动后的一两分钟里干活。那段时间它要读 Claude 窗口里的几千个控件，会用一些 CPU。有没成功的话最多再跟进约 15 分钟，等待期间不占 CPU。

### 怎么测的

仓库里带两个测试，都不碰真的 Claude，也不需要任何权限：

```bash
./tests/run.sh             # 逻辑检查：读设置、读 session 文件、读日志、认开关的规则、菜单文字
./tests/standin-check.sh   # 用一个替身 App 代替 Claude，实际跑一遍编好的程序
```

第二个测试检查的是：替身启动能被发现、会安排一次恢复、没成功会重试、替身中途退出时恢复立刻停下、锁屏时不动手只记一笔并通知一次、没有权限时不动手并通知一次，以及空闲时被唤醒的次数。

这个测试里 RC Keeper 运行在测试模式：盯的是替身而不是 Claude，不调用「辅助功能」，不打开任何 `claude://` 链接，"有没有锁屏"由测试自己指定，文件都写在临时文件夹里。

**测不到的部分**：在真的 Claude 窗口里找开关、按开关。这一段代码和作者自己用的版本是一样的，但公开版整体没有在真的 Claude 上跑过。

## 已知限制

- 没有苹果开发者签名，所以下载的安装包第一次打开要手动放行，每次升级后要重新授权「辅助功能」。
- Claude 改界面就可能失效，见上。
- 锁屏时做不了，解锁后补做。"解锁后补做"这一步，作者自己那份的运行日志里有过一次成功记录（2026-12-04，6 个全部恢复），没有专门反复测过。
- 开在单独小窗口里的 session 恢复不可靠。
- 它会把所有置顶 session 的 Remote Control 都打开，不区分重启前的状态。
- 只在一台 Mac 上用过（Apple 芯片，macOS 27，英文界面的 Claude）。Intel 版本只编译过，没有运行过。macOS 13 到 26 没有验证。
- 下面这些情况代码里有处理，但没有在真的 Claude 上专门验证过：Claude 更新时几秒内连续启动两次；恢复到一半锁屏；Claude 启动特别慢；Claude 在运行但窗口被关掉；Mac 刚开机网络还没连上；你正在 Claude 里打字时等你停手；按完开关后核对是不是连到了别的 session；Claude 卡死时不跟着卡住。

## 许可证

[MIT](LICENSE)。随便用，随便改。

Claude 是 Anthropic 的产品和商标。本项目与 Anthropic 无关，也没有得到它的认可。

---

**English in one line:** an unofficial macOS menu bar app that turns Remote Control back on for your pinned Claude Code sessions after the Claude desktop app restarts, by pressing the switch through the Accessibility API (so it needs that permission, and can break when Claude's interface changes). Build with `./install.sh`. MIT licensed.
