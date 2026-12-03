local content = require("codediff.core.git.content")

describe("git content encoding decoding", function()
  it("preserves pure ASCII on the fast path", function()
    local raw = "local x = 1\nreturn x\n"
    assert.equals(raw, content.decode_content(raw, "ucs-bom,utf-8,cp936,latin1"))
  end)

  it("preserves valid UTF-8 without falling back to cp936", function()
    local raw = "你好世界\n第二行\n"
    assert.equals(raw, content.decode_content(raw, "ucs-bom,utf-8,cp936,chinese"))
  end)

  it("decodes CP936/GBK Chinese bytes according to fileencodings", function()
    -- "你好世界\n第二行\n" encoded in CP936
    local cp936 = string.char(0xc4, 0xe3, 0xba, 0xc3, 0xca, 0xc0, 0xbd, 0xe7, 0x0a, 0xb5, 0xda, 0xb6, 0xfe, 0xd0, 0xd0, 0x0a)
    assert.equals("你好世界\n第二行\n", content.decode_content(cp936, "ucs-bom,utf-8,cp936,chinese"))
  end)

  it("strips UTF-8 BOM only when ucs-bom is in fileencodings", function()
    local with_bom = "\xef\xbb\xbf你好\n"
    assert.equals("你好\n", content.decode_content(with_bom, "ucs-bom,utf-8"))
    assert.equals(with_bom, content.decode_content(with_bom, "utf-8"))
  end)

  it("decodes UTF-16LE BOM content and normalizes CRLF", function()
    -- UTF-16LE BOM + "你好\r\n"
    local u16le = string.char(0xff, 0xfe, 0x60, 0x4f, 0x7d, 0x59, 0x0d, 0x00, 0x0a, 0x00)
    assert.equals("你好\n", content.decode_content(u16le, "ucs-bom,utf-8"))
  end)

  it("leaves binary content with NUL bytes untouched", function()
    local binary = string.char(0x89, 0x50, 0x4e, 0x47, 0x00, 0xc4, 0xe3)
    assert.equals(binary, content.decode_content(binary, "ucs-bom,utf-8,cp936,latin1"))
  end)

  it("skips encodings that introduce replacement question marks", function()
    -- 0x80 0x20 is invalid in cp936 (would yield "?? " if accepted), valid in latin1
    local bytes = string.char(0xe9, 0x20, 0x61)
    assert.equals(vim.iconv(bytes, "latin1", "utf-8"), content.decode_content(bytes, "ucs-bom,utf-8,cp936,latin1"))
  end)
end)
