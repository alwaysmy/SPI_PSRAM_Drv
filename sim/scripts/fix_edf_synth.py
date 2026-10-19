# -*- coding: utf-8 -*-
# 修 build_project_mode.tcl：去 .v 空壳 + edf 标记综合 + 去重复 edf 行
import io

p = 'syn/scripts/build_project_mode.tcl'
s = io.open(p, encoding='utf-8').read()

# 1) 去 xillyusb_core.v 行
old = '  "[file normalize $PRJ_DIR/rtl/usb/xillyusb_core.v]" \\\n'
assert old in s, "remove .v"
s = s.replace(old, "")

# 2) 去重复 edf 行（第 29 行是前面 patch 留下的重复）
old = '  "[file normalize $PRJ_DIR/syn/edf/xillyusb_core.edf]" \\\n  ]'
assert old in s, "dup edf tail"
s = s.replace(old, "  ]")

# 3) edf 标记参与综合
old = "add_files -norecurse -fileset [get_filesets sources_1] $srcs"
new = """add_files -norecurse -fileset [get_filesets sources_1] $srcs
# xillyusb_core.edf：标记参与综合与实现（EDIF 网表替代 RTL 综合）
set xedf [get_files xillyusb_core.edf]
set_property USED_IN_SYNTHESIS true $xedf
set_property USED_IN_IMPLEMENTATION true $xedf
set_property FILE_TYPE {EDIF} $xedf"""
assert old in s, "edf props"
s = s.replace(old, new)

io.open(p, 'w', encoding='utf-8').write(s)
print('fixed')
