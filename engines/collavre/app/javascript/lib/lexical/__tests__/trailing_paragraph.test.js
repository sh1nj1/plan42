/**
 * @jest-environment jsdom
 */
import {
  createEditor,
  $getRoot,
  $getSelection,
  $isRangeSelection,
  DELETE_CHARACTER_COMMAND,
  COMMAND_PRIORITY_EDITOR,
  $createNodeSelection,
  $setSelection,
  $createParagraphNode,
  $createTextNode,
  $applyNodeReplacement,
  DecoratorNode,
} from "lexical"
import { registerRichText } from "@lexical/rich-text"
import { UploadAnchorNode } from "../upload_anchor_node"
import { ensureTrailingParagraph, registerTrailingParagraph } from "../trailing_paragraph"

// Stand-in for the production image/video/attachment nodes (those are .jsx and
// can't be imported here). Like those nodes, it is keyboard-selectable.
class TestImageNode extends DecoratorNode {
  __src
  static getType() { return "image" }
  static clone(n) { return new TestImageNode(n.__src, n.__key) }
  static importJSON() { return $createImage("") }
  constructor(src = "", key) { super(key); this.__src = src }
  createDOM() { return document.createElement("span") }
  updateDOM() { return false }
  decorate() { return null }
}
function $createImage(src) { return $applyNodeReplacement(new TestImageNode(src)) }

function newEditor(nodes = [TestImageNode]) {
  return createEditor({ namespace: "t", nodes, onError: (e) => { throw e } })
}

function rootTypes(editor) {
  let types = []
  editor.getEditorState().read(() => {
    types = $getRoot().getChildren().map((c) => c.getType())
  })
  return types
}

describe("ensureTrailingParagraph (pure helper)", () => {
  test("appends a paragraph when the last root child is a decorator", () => {
    const editor = newEditor()
    editor.update(() => {
      const root = $getRoot()
      root.clear()
      const p = $createParagraphNode()
      p.append($createTextNode("hello"))
      root.append(p, $createImage("https://lipcoding.kr/x.png"))
      ensureTrailingParagraph(root)
    }, { discrete: true })
    expect(rootTypes(editor)).toEqual(["paragraph", "image", "paragraph"])
  })

  test("image-only content becomes editable (image + trailing paragraph)", () => {
    const editor = newEditor()
    editor.update(() => {
      const root = $getRoot()
      root.clear()
      root.append($createImage("https://lipcoding.kr/x.png"))
      ensureTrailingParagraph(root)
    }, { discrete: true })
    expect(rootTypes(editor)).toEqual(["image", "paragraph"])
  })

  test("no-op when the last child is already a paragraph", () => {
    const editor = newEditor()
    editor.update(() => {
      const root = $getRoot()
      root.clear()
      root.append($createImage("a"), $createParagraphNode())
      ensureTrailingParagraph(root)
    }, { discrete: true })
    expect(rootTypes(editor)).toEqual(["image", "paragraph"])
  })
})

describe("registerTrailingParagraph (RootNode transform)", () => {
  test("fires on update: trailing image gets a paragraph appended automatically", () => {
    const editor = newEditor()
    registerTrailingParagraph(editor)
    // Simulate editing that leaves an image as the last block.
    editor.update(() => {
      const root = $getRoot()
      root.clear()
      const p = $createParagraphNode()
      p.append($createTextNode("hello"))
      root.append(p, $createImage("https://lipcoding.kr/x.png"))
    }, { discrete: true })
    expect(rootTypes(editor)).toEqual(["paragraph", "image", "paragraph"])
  })

  test("terminates (does not append unboundedly)", () => {
    const editor = newEditor()
    registerTrailingParagraph(editor)
    editor.update(() => {
      const root = $getRoot()
      root.clear()
      root.append($createImage("a"))
    }, { discrete: true })
    // exactly one trailing paragraph, not many
    expect(rootTypes(editor)).toEqual(["image", "paragraph"])
  })
})

describe("backspace after an attachment", () => {
  test("removes the attachment and keeps the editable paragraph selected", () => {
    const editor = newEditor()
    registerRichText(editor)
    registerTrailingParagraph(editor)
    editor.update(() => {
      const paragraph = $createParagraphNode()
      $getRoot().append($createImage("a"), paragraph)
      paragraph.select()
      editor.dispatchCommand(DELETE_CHARACTER_COMMAND, true)
    }, { discrete: true })

    expect(rootTypes(editor)).toEqual(["paragraph"])
    editor.getEditorState().read(() => {
      const selection = $getSelection()
      expect($isRangeSelection(selection)).toBe(true)
      expect(selection.anchor.getNode()).toBe($getRoot().getFirstChild())
    })
  })

  class TestUploadAnchorNode extends UploadAnchorNode {
    static getType() { return "test-upload-anchor" }
    static clone(node) { return new TestUploadAnchorNode(node.__key) }
    static importJSON() { return new TestUploadAnchorNode() }
    static importDOM() { return null }
  }

  test.each([
    ["forward delete", false, (p) => p.select()],
    ["missing selection", true, () => $setSelection(null)],
    ["node selection", true, () => $setSelection($createNodeSelection())],
    ["a text range", true, (p) => $createTextNodeIn(p).select(0, 1)],
    ["a caret in text", true, (p) => $createTextNodeIn(p).selectEnd()],
    ["a previous paragraph", true, (p) => p.select(), () => $createParagraphNode()],
    ["an upload anchor", true, (p) => p.select(), () => $applyNodeReplacement(new TestUploadAnchorNode())],
  ])("defers %s to Lexical", (_label, backward, select, previous = () => $createImage("a")) => {
    const editor = newEditor([TestImageNode, TestUploadAnchorNode])
    registerTrailingParagraph(editor)
    // The built-in handler may call browser selection APIs absent in jsdom.
    let receivedDirection
    editor.registerCommand(DELETE_CHARACTER_COMMAND, (direction) => {
      receivedDirection = direction
      return true
    }, COMMAND_PRIORITY_EDITOR)

    editor.update(() => {
      const paragraph = $createParagraphNode()
      $getRoot().append(previous(), paragraph)
      select(paragraph)
      editor.dispatchCommand(DELETE_CHARACTER_COMMAND, backward)
    }, { discrete: true })
    expect(receivedDirection).toBe(backward)
  })

  function $createTextNodeIn(paragraph) {
    const text = $createTextNode("ab")
    paragraph.append(text)
    return text
  }
})
