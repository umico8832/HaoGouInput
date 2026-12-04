# 核心归档与对接接口

输入程序基于锁定的搜狗 Mac 6.25.1.11973 二进制，没有原厂完整源码。本文维护冻结边界与进程内接口；历史修复与验证记录见[版本里程碑](../project/history.md)。

## 原生指令与资源保护

`work/base_program.json` 锁定主程序和设置程序原始可执行文件的哈希，不匹配时在修改前停止。`work/core_integrity.py` 对照原始指令和已登记补丁，要求其他指令不变，并逐文件检查内置引擎资源。补丁数量与资源清单直接查工具及配置，不在本文维护第二份。

新补丁必须登记，不能以离线、性能或线程调整为由绕过完整性检查。引擎调用留在原线程；外围统计文件写入可用后台串行队列，原生保存与模型加载不能盲目移到后台。旧核心归档保持原样，登记新补丁后的构建不能宣称与旧归档原生字节完全相同。

## 组件边界

`work/component_policy.py` 统一组件删除规则并检查产物。移除的辅助程序、语音、手写、通讯录界面、账号同步、联网库及额外皮肤不得重新进入构建。原候选框、输入配置、双拼方案及默认深浅皮肤保留。按依赖保留的共享资源不能只凭名称删除。

`SGSkinDataSource.loadCandPictures` 依赖候选图片，`JPEngine.startEngine` 加载 `updatecontext.js`，本地状态栏依赖 JavaScript 桥接；相关依据来自符号和 ARM64 反汇编，静态引用不能证明每条路径实际执行。待确认资源以策略清单为准，不扩大物理删除范围。

`work/candidate_skin.py` 登记默认浅色和深色皮肤中候选框角标 S 换成 H 的资源替换，逐个锁定原图与替换图的 SHA-256。构建签名前从 `work/assets/candidate-skin/out/` 复制已登记的 PNG，完整性检查逐文件核对这两套皮肤及共享皮肤资源。`make_h.py` 保留原图处理过程，构建直接使用已交付的 PNG。

## 私有核心归档

```sh
make components
make core-capsule
python3 work/core_capsule.py verify --capsule work/private/core-capsules/<归档目录>
python3 work/core_capsule.py check-core --capsule work/private/core-capsules/<归档目录> --app work/build/SGOffInput.app
```

归档只接受签名与后台验收哈希一致的构建，保存在 `work/private/core-capsules/`，每次生成新目录，不提交或覆盖旧归档。归档保留完整签名包作为运行载体，冻结主程序原生区域、库依赖和主程序资源；输入逻辑、候选框和共享代码仍在同一可执行文件内。

对接库、宿主兼容库和设置程序属于外围。核心对照允许外围设置改变，发布前仍须重新签名、完整性检查及相关验收；拒绝核心资源增加、丢失、外部链接或原生区域变化。核心指纹包含签名前的原生文件及 `__LINKEDIT`，只排除签名尾部和因签名长度改变的四个元数据字段；重新签名不允许任意链接数据变化。完整归档另外按所有文件哈希及签名检查，原生指纹通过不能替代全资源对照，生成的菜单 PDF 元数据也可能影响后者。

`check-core` 对照构建产物时，仅在路径、归档原图哈希和产物替换图哈希均匹配登记项时接受角标变更。`verify` 仍按归档创建时记录的哈希核对原件。

个人学习与统计不归档进程序，不以旧数据覆盖新学习。工具不安装、启用或停止输入法；归档不能直接作为安装器的回退目录，见[安装与清理](../development/install-and-cleanup.md)。后台基线的报告性质由[验收分级](../development/testing.md#验收分级)解释。

## 接口 v1

头文件为 `work/input_core_adapter.h`，实现为 `work/input_core_adapter.mm`；`HaoGouCoreBridge.dylib` 提供 `HaoGouInputCore`。

| 接口 | 行为 |
|---|---|
| `attachWithError:` | 连接已初始化的原引擎，校验宿主、底包和原方法 ABI |
| `resetWithError:` | 使用原流程清空并重置组合 |
| `appendInput:error:` | 按原顺序增量加入、转换和刷新，拒绝时保留已处理状态并报错 |
| `candidatesWithError:` | 返回独立候选文字快照，无候选时返回空数组 |
| `selectCandidateAtIndex:error:` | 原生选词并返回完整提交；分段组合返回 `HaoGouCoreCommitNotReady`，保留状态供继续选词；无中文候选时保留索引 0 提交字母数字的行为 |
| `learnSelectionWithError:` | 明确选择后调用原学习流程，每次选择仅提交一次学习 |
| `saveLearningWithError:` | 同步保存并报告保护层观察到的文件替换错误；成功不能证明所有原生路径均已落盘，仍需隔离重启验证 |
| `inputConfigurationWithError:` | 只读获取默认中英文、简繁体与全半角 |
| `deleteBackwardWithError:` | 沿用原退格行为 |
| `applyLocalSettings:error:` | 通过原流程写入限定默认状态，主题固定为深色，不开放任意配置修改 |

所有操作限制在宿主进程主线程，同进程复用同一对接对象。接口拒绝其他宿主；不监听键盘、不激活窗口、不联网、不维护独立词库或候选排序，不在初始化时接管原候选框。调用方独占当前组合，不能让两套界面同时修改状态。系统事件处理、分页与快捷键沿用原程序，接口范围限于进程内。

## 验证入口

`make verify-adapter` 对照原生输入、退格、选择、学习与保存；`core_capsule_regressions.py` 检查冻结边界；真实输入检查由 `make accept` 执行。测试只使用隔离程序和合成资料；系统无法启用测试源时按[测试规则](../development/testing.md#测试隔离与-ht-会话)报告缺口。
