# 开发启动：手牌定位诊断与下一轮实验（2026-11-10）

来源：本会话用户“启动本项目开发”；本次文件核验、真实运行输出分别标注，不把历史计划当作实施命令。

当前工程：`D:\doudizhu-counter-ascii-baseline-20261105\project`。
Sentinel：`proj-b6372c57`；工程无 Git，分支和提交不适用。本轮开始前留档的 102 个文件哈希未变。

## 当前事实与时间边界

- [文件核验] 已有 10 条 hand/rank_multiset 人工确认，`output/hand_review_validation_20261106_01/validation_report.json` 为 valid/complete；范围不包括逐牌框、桌面和整图真值。
- [文件核验] `tools/adapt_hand_review.py` 已实现只读适配诊断；旧交接中“等待复核”“适配器未建立”已过时。2026-11-06 诊断为 10 项零精确匹配、TP=0、FP=0、FN=99，正式评分 not_implemented，formal_metrics=null。
- [实际运行验证] 本轮修改前全量 pytest：502 passed，退出码 0。原始命令和输出见证据目录中的 `baseline-pytest.command.json`、`baseline-pytest.stdout.log` 和 `baseline-pytest.xml`。旧 417 项是更早的历史日志。
- [待核实] Windows 11、GUI 真机使用、真实泛化质量、正式评分仍没有本轮验证。本轮测试不构成 Sentinel 独立验收通过。

## 本轮开发范围

新增 `tools/diagnose_hand_detection.py` 与合成回归测试，解释现有检测器在手牌 ROI 上的轮廓过滤行为。独立 CLI 消费既有 image_manifest.json 的图片身份、尺寸和 hand ROI，不读取其中的机器点数作为真值。

输出：原始轮廓数、每轮廓尺寸/长宽比/填充率、过滤原因、真实 CardDetector 保留框及输入前后 SHA-256。坐标为 ROI 坐标，记录 source_offset，可还原到原图。一个轮廓可有多个原因，原因次数不等于轮廓数。

过滤解释绑定当前 recognizer.py SHA-256；实现变化则拒绝套用旧规则。真实框直接调用现有检测器，诊断规则不参与生成或补充牌框。

本轮不修改识别器、门限、模板、模型、图像、标注、配置、GUI、跟踪器或扣牌逻辑。只更新陈旧说明，保留原历史正文。没有 Git 初始化或自动提交。尚未配置验收。

## 运行方法与证据

在项目根目录运行，输出文件必须尚不存在、父目录已存在：

```powershell
& 'D:\doudizhu-counter\.venv\Scripts\python.exe' -B -m tools.diagnose_hand_detection `
  --project-root 'D:\doudizhu-counter-ascii-baseline-20261105\project' `
  --manifest 'D:\doudizhu-counter-ascii-baseline-20261105\project\output\run_real_baseline_round2_final_20261105\image_manifest.json' `
  --output '<全新的报告路径.json>'
```

退出码：0=诊断与输入完整性检查完成；1=输入错误或不完整/变化；2=输出已存在。诊断完成不等于识别达标。原始清单与截图前后哈希要一致，不能用输入读取错误冒充完整性通过。

本轮证据目录：`D:\Codex-Desktop\Documents\Codex\2026-11-10\d-doudizhu\outputs\dev-start-20261110`。
包括开发前 Sentinel 全文、源码/数据快照、真实命令与日志、全量 JUnit、诊断 JSON、修改清单、开发交接及回读结果。具体最终运行结论以该目录 `development-report.md` 为准；不能把上述使用示例当成运行输出。

## 下一轮识别实验的最小范围与判断口径

1. 当前 10 张图已经参与开发，仅作复现样本，不当独立验证集。保留原始图像、人工 hand/rank_multiset 和关联哈希，按 game_id/holding_id 划分数据，防止同一局相邻截图跨集合泄漏。
2. 先在独立实验模块比较重叠手牌区域的候选字形定位，输出候选位置和失败原因，不能用人工牌数补峰、用机器点数填真值或降低扣牌门限。
3. 候选字形定位与点数分类分开检查。现有人工数据只有多重集，不能计算逐牌框的 Precision/Recall；若要评分定位，先取得独立的人工框标注和标注版本。
4. 分类继续保留原始匹配分、第二名、分差、工程状态，不能把 raw_score 当概率。只有独立样本、评分口径及负向安全测试具备后，才考虑替换生产管线。
5. 本轮工具的功能完成条件：合成图解释符合真实检测输出；错误图片绑定/ROI/重复条目被拒绝；旧输出不覆盖；输入哈希变化非零；既有测试不删、不跳过、不降低断言。真实截图诊断只报告轮廓行为，不冒充准确率提升。

下一步是依据本轮轮廓证据决定候选定位实验；正式评分、可信 Sentinel 验收配置和 Windows 11 验证仍为未完成任务。
