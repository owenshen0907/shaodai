#!/usr/bin/env python3
"""生成右键「新建文件」用的三份空白底子：App/Templates/blank.{docx,xlsx,pptx}。

内容是手写的最小结构，不含任何第三方模板。改了这里再跑一次：python3 -I scripts/make_templates.py
"""
import os
import zipfile

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "App", "Templates")
HEAD = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
PKG = "http://schemas.openxmlformats.org/package/2006"
DOC = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
OFFICE = "application/vnd.openxmlformats-officedocument."


def types(parts):
    rows = "".join(f'<Override PartName="{name}" ContentType="{OFFICE}{kind}+xml"/>' for name, kind in parts)
    return (f'{HEAD}<Types xmlns="{PKG}/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            f'<Default Extension="xml" ContentType="application/xml"/>{rows}</Types>')


def rels(items):
    rows = "".join(f'<Relationship Id="rId{i}" Type="{DOC}/{kind}" Target="{target}"/>' for i, (kind, target) in enumerate(items, 1))
    return f'{HEAD}<Relationships xmlns="{PKG}/relationships">{rows}</Relationships>'


def write(name, files):
    os.makedirs(OUT, exist_ok=True)
    with zipfile.ZipFile(os.path.join(OUT, name), "w", zipfile.ZIP_DEFLATED) as package:
        for path, text in files.items():
            # 时间写死，内容没变时文件也一个字节不变。
            info = zipfile.ZipInfo(path, (2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            package.writestr(info, text)


W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
write("blank.docx", {
    "[Content_Types].xml": types([("/word/document.xml", "wordprocessingml.document.main"), ("/word/styles.xml", "wordprocessingml.styles")]),
    "_rels/.rels": rels([("officeDocument", "word/document.xml")]),
    "word/_rels/document.xml.rels": rels([("styles", "styles.xml")]),
    "word/document.xml": f'{HEAD}<w:document {W}><w:body><w:p/><w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr></w:body></w:document>',
    "word/styles.xml": f'{HEAD}<w:styles {W}><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Helvetica Neue" w:hAnsi="Helvetica Neue" w:eastAsia="PingFang SC"/><w:sz w:val="24"/><w:szCs w:val="24"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:line="320" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style></w:styles>',
})

S = f'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="{DOC}"'
write("blank.xlsx", {
    "[Content_Types].xml": types([("/xl/workbook.xml", "spreadsheetml.sheet.main"), ("/xl/worksheets/sheet1.xml", "spreadsheetml.worksheet"), ("/xl/styles.xml", "spreadsheetml.styles")]),
    "_rels/.rels": rels([("officeDocument", "xl/workbook.xml")]),
    "xl/_rels/workbook.xml.rels": rels([("worksheet", "worksheets/sheet1.xml"), ("styles", "styles.xml")]),
    "xl/workbook.xml": f'{HEAD}<workbook {S}><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>',
    "xl/worksheets/sheet1.xml": f'{HEAD}<worksheet {S}><sheetData/></worksheet>',
    "xl/styles.xml": f'{HEAD}<styleSheet {S}><fonts count="1"><font><sz val="12"/><name val="PingFang SC"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>',
})

P = f'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="{DOC}" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"'
GROUP = '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'


def shape(number, name, kind, frame="", text=""):
    place = f'<a:xfrm><a:off x="{frame[0]}" y="{frame[1]}"/><a:ext cx="{frame[2]}" cy="{frame[3]}"/></a:xfrm>' if frame else ""
    run = f'<a:r><a:rPr lang="zh-CN"/><a:t>{text}</a:t></a:r>' if text else '<a:endParaRPr lang="zh-CN"/>'
    return (f'<p:sp><p:nvSpPr><p:cNvPr id="{number}" name="{name}"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph {kind}/></p:nvPr></p:nvSpPr>'
            f'<p:spPr>{place}</p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p>{run}</a:p></p:txBody></p:sp>')


def level(size, bold=""):
    return f'<a:lvl1pPr algn="l"><a:defRPr sz="{size}"{bold}><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mn-lt"/><a:ea typeface="+mn-ea"/></a:defRPr></a:lvl1pPr>'


TITLE, BODY = (914400, 914400, 10363200, 1143000), (914400, 2286000, 10363200, 3657600)
COLORS = {"dk1": "1B2622", "lt1": "FFFFFF", "dk2": "13201D", "lt2": "F5F7F5", "accent1": "FFA940", "accent2": "22332F", "accent3": "5B8C7B", "accent4": "C46A2B", "accent5": "7A8F87", "accent6": "D9B27C", "hlink": "1F6F8B", "folHlink": "6B5B7B"}
FILL = '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>' * 3
LINE = '<a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>' * 3
FONT = '<a:latin typeface="Helvetica Neue"/><a:ea typeface="PingFang SC"/><a:cs typeface=""/>'
write("blank.pptx", {
    "[Content_Types].xml": types([("/ppt/presentation.xml", "presentationml.presentation.main"), ("/ppt/slideMasters/slideMaster1.xml", "presentationml.slideMaster"),
                                  ("/ppt/slideLayouts/slideLayout1.xml", "presentationml.slideLayout"), ("/ppt/slides/slide1.xml", "presentationml.slide"), ("/ppt/theme/theme1.xml", "theme")]),
    "_rels/.rels": rels([("officeDocument", "ppt/presentation.xml")]),
    "ppt/_rels/presentation.xml.rels": rels([("slideMaster", "slideMasters/slideMaster1.xml"), ("slide", "slides/slide1.xml"), ("theme", "theme/theme1.xml")]),
    "ppt/presentation.xml": f'{HEAD}<p:presentation {P}><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:sldIdLst><p:sldId id="256" r:id="rId2"/></p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>',
    "ppt/slideMasters/_rels/slideMaster1.xml.rels": rels([("slideLayout", "../slideLayouts/slideLayout1.xml"), ("theme", "../theme/theme1.xml")]),
    "ppt/slideMasters/slideMaster1.xml": f'{HEAD}<p:sldMaster {P}><p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg><p:spTree>{GROUP}{shape(2, "Title", "type=&quot;title&quot;".replace("&quot;", chr(34)), TITLE, "标题")}{shape(3, "Body", "type=&quot;body&quot; idx=&quot;1&quot;".replace("&quot;", chr(34)), BODY, "正文")}</p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle>{level(4000, " b=" + chr(34) + "1" + chr(34))}</p:titleStyle><p:bodyStyle>{level(2400)}</p:bodyStyle><p:otherStyle/></p:txStyles></p:sldMaster>',
    "ppt/slideLayouts/_rels/slideLayout1.xml.rels": rels([("slideMaster", "../slideMasters/slideMaster1.xml")]),
    "ppt/slideLayouts/slideLayout1.xml": f'{HEAD}<p:sldLayout {P} type="obj"><p:cSld name="标题和正文"><p:spTree>{GROUP}{shape(2, "Title", "type=" + chr(34) + "title" + chr(34), text="标题")}{shape(3, "Body", "idx=" + chr(34) + "1" + chr(34), text="正文")}</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>',
    "ppt/slides/_rels/slide1.xml.rels": rels([("slideLayout", "../slideLayouts/slideLayout1.xml")]),
    "ppt/slides/slide1.xml": f'{HEAD}<p:sld {P}><p:cSld><p:spTree>{GROUP}{shape(2, "Title", "type=" + chr(34) + "title" + chr(34))}{shape(3, "Body", "idx=" + chr(34) + "1" + chr(34))}</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>',
    "ppt/theme/theme1.xml": f'{HEAD}<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Blank"><a:themeElements><a:clrScheme name="Blank">' + "".join(f'<a:{k}><a:srgbClr val="{v}"/></a:{k}>' for k, v in COLORS.items()) + f'</a:clrScheme><a:fontScheme name="Blank"><a:majorFont>{FONT}</a:majorFont><a:minorFont>{FONT}</a:minorFont></a:fontScheme><a:fmtScheme name="Blank"><a:fillStyleLst>{FILL}</a:fillStyleLst><a:lnStyleLst>{LINE}</a:lnStyleLst><a:effectStyleLst>{"<a:effectStyle><a:effectLst/></a:effectStyle>" * 3}</a:effectStyleLst><a:bgFillStyleLst>{FILL}</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>',
})
print("写好了", sorted(os.listdir(OUT)))
