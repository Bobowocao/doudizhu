> **2026-11-10 当前状态更正**：本工程已启动手牌定位诊断开发。已有10条有效人工 hand/rank_multiset 确认和只读适配器；2026-11-06真实诊断仍零精确匹配，正式评分未实现。本轮修改前全量测试实跑502通过。最新范围、证据和运行方法见 [开发启动记录](docs/DEVELOPMENT_START_20261110.md)。下面保留历史正文，旧环境、旧测试数字和“等待人工复核”不代表当前状态。尚未配置验收。

# 功能清单

## 已实现（均已实跑，见 TEST_REPORT.md）

- [x] 完整目录骨架：app/capture/vision/tracking/models/dataset/
      game_profiles/state/display/api/tests/tools/output/
- [x] Python 环境与依赖：requirements.txt、run.bat（Windows）、run.sh
- [x] 截图导入：单张、批量、文件夹；显示原图；图片与记录留档
      （output/imported/、output/records.jsonl）
- [x] 扑克牌识别（基线）：OpenCV 预处理、轮廓定位、模板匹配、
      输出点数 + 置信度；识别模块独立（models/base.py）
- [x] 低置信度处理：默认 <0.60 不扣牌，进待确认，双击确认才扣
- [x] 识别失败留档：无牌返回空、不编结果；可视化画框图存 output/visualized/
- [x] 记牌规则：54 张、固定顺序、剩余统计、确认后扣减、重复截图不重扣、
      人工修正（点减 1 / 直接设定）、手动重置、牌局 JSON 保存/读取
- [x] Windows 记牌器 UI：PySide6、石墨灰半透明、15 列 × 2 行、
      牌名暗金、数量按 4/3-2/1/0 分色、点击减 1、重置、折叠
- [x] 自动化测试：17 项（统计、去重、低置信度、修正、重置、批量导入、
      识别、可视化、全链路、UI 冒烟），实跑 17/17
- [x] 合成测试图工具：tools/make_synthetic.py（仅用于基础验证）

## 尚未完成 / 明确不做

- [ ] 真实游戏截图高准确率识别：无真实截图，未验证；重叠牌面、
      不同字体/花色/缩放下模板基线已知会失效，需真实数据迭代或换 YOLO
- [ ] YOLO / 分类模型版识别器：接口已留，实现未做
- [ ] 陕西挖坑、陕西三带：game_profiles 只做了标准斗地主，扩展未做
- [ ] AI 出牌建议：接口已留（api/strategy.py），功能未实现
- [ ] Windows 11 真机验证：本环境为 Linux，run.bat 未在 Windows 真机跑过
- [ ] 后台录屏、隐藏自动截图：按规格明确不做，不在路线图里
