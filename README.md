# XiqueerLiquidGlass

喜鹊儿 App 液态玻璃底栏注入插件。

## 这是什么

注入后底栏变成 iOS 26 液态玻璃胶囊样式。原理：让
`UIDesignRequiresCompatibility` 读数为 NO 打开新设计，并处理宿主
自定义底栏（CYTabBar / KGOTabBar）与系统 UITabBar 的关系，
保证只显示一份底栏。

## 怎么用

把 `XiqueerLiquidGlass.dylib` 注入喜鹊儿 IPA 后重签安装。

## v6 修复

v5 真机：胶囊在、灰条没了、切 tab 不消失，但每 tab 图标文字仍
双份——自定义按钮不在 CY/KGO 容器与系统底栏子树内，是宿主在
窗口层单独挂的覆盖层。v6 改为全窗口递归扫描底栏行区域，强制
隐藏非系统按钮（UIControl/图标/文字/含图标文字的容器），每次
layout、页面 layout、切 tab 后（立即/0.35s/1s）反复执行防宿主
恢复；滚动视图内页面内容不碰。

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

## v7 修复

v6 双份没了，但当前选中 tab 没有原生液态玻璃灰底衬 pill，或
pill 不跟随切换。根因：清底栏背景时把 `_UITabBarBackground`
内的非 effect 子视图全藏了，选中 pill 就在那层；宿主切 tab
也不一定同步系统底栏 `selectedItem`。v7 只清全宽背景本身、
恢复 pill 子树可见，底栏内只藏按钮类叶子；切 tab 后把
`selectedItem` 对齐控制器索引并强制重布局。

## v8 修复

v7 真机：tab 图标文字全没了，只剩空胶囊和错位灰衬。根因：v7
递归进普通容器隐藏其中的图标/文字/控件叶子，藏掉的正是系统
按钮自己的内容；同步 `selectedItem` 也一并回退。v8 回到 v6
隐藏形态（非系统子视图整棵隐藏、不下钻），系统底栏整棵子树
强制可见，自定义内容在每次 layout 末尾重新隐藏；选中 pill
不单独处理。

## v9 修复

照微信原生液态玻璃底栏视频对齐细节：悬浮胶囊贴近屏底（底距
约 10pt，系统底栏下移抵消安全区）、选中灰 pill 跟随 tab 滑动
动画（切 tab 同步 `selectedItem` 并以弹簧动画过渡，不强制布局
以免 pill 跳变）、选中图标实心黑/未选描边黑（tint 与
unselectedItemTintColor 均黑）、内容延伸到胶囊下透出（滚动
inset 含指示器）。v8 已恢复的系统一份图标与隐藏逻辑不动；
v7 图标全没是其隐藏递归所致，非 selectedItem 同步。
