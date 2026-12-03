# QuietFacet 项目指引

- 将项目文档放在 `doc/` 目录。
- 应用与扩展使用 Swift，全部应用界面使用 AppKit。HTML 交互原型供设计评审，发布目标的界面只依赖原生系统框架。
- 规划、实现或评审用户行为时，先阅读 [需求设计](doc/requirements.md)。
- 修改交互状态、权限处理或数据归属时，阅读 [逻辑设计](doc/design/logic-design.md)。
- 搭建工程、选用系统 API 或调整模块边界时，阅读 [开发设计](doc/design/development-design.md)。
- 执行原生开发和验收时，按 [开发计划](doc/development-plan.md) 的依赖和完成条件推进。
