# XiqueerLiquidGlass

喜鹊儿 App 液态玻璃底栏注入插件。

## 这是什么

注入后底栏变成 iOS 26 液态玻璃胶囊样式。原理：让
`UIDesignRequiresCompatibility` 读数为 NO 打开新设计，并处理宿主
自定义底栏（CYTabBar / KGOTabBar）与系统 UITabBar 的关系，
保证只显示一份底栏。

## 怎么用

把 `XiqueerLiquidGlass.dylib` 注入喜鹊儿 IPA 后重签安装。

## v5 修复

v3 注入后底栏图标文字双份错位、胶囊双层描边。根因：新设计打开后
系统 UITabBar 自己画玻璃胶囊和按钮，宿主自定义按钮不在 KGOTabBar
的直接子视图里没被隐藏，插件又在 CYTabBar 里加了第二个胶囊。
v5 改为：有系统底栏时只留系统底栏、递归隐藏自定义按钮、不加插件
胶囊；没有系统底栏时才画插件胶囊，并按按钮实际位置对齐。

v5 另含：去掉原 App 自带底栏灰色区域只留玻璃胶囊；切换 tab 时
液态玻璃底栏常驻不消失；四个 tab 页底部统一，内容延伸到屏底、
胶囊同位置。

## 构建

GitHub Actions（macos-15）自动构建并发布 Release，本地 `make` 亦可。
