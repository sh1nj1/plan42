import { LinkNode } from "@lexical/link"
import { $applyNodeReplacement } from "lexical"

// The URL helpers are plain functions shared with the (eagerly loaded) link
// click navigation; they live outside this Lexical module so that importing
// them does not pull Lexical into the initial bundle.
import { creativeIdFromUrl } from "../utils/creative_link_url"

export { collavreMountPath, creativeIdFromUrl } from "../utils/creative_link_url"

export class CreativeLinkNode extends LinkNode {
  __creativeId

  static getType() {
    return "creative-link"
  }

  static clone(node) {
    return new CreativeLinkNode(
      node.__url,
      node.__creativeId,
      { rel: node.__rel, target: node.__target, title: node.__title },
      node.__key
    )
  }

  constructor(url = "", creativeId = null, attributes = {}, key) {
    super(url, attributes, key)
    this.__creativeId = Number(creativeId || creativeIdFromUrl(url)) || null
  }

  createDOM(config) {
    const element = super.createDOM(config)
    if (this.__creativeId) element.dataset.creativeId = String(this.__creativeId)
    return element
  }

  updateDOM(prevNode, element, config) {
    super.updateDOM(prevNode, element, config)
    const creativeId = this.getCreativeId()
    if (creativeId) {
      element.dataset.creativeId = String(creativeId)
    } else {
      delete element.dataset.creativeId
    }
    return false
  }

  static importDOM() {
    return {
      a: (element) => {
        const creativeId = Number(element.dataset.creativeId) || creativeIdFromUrl(element.getAttribute("href"))
        if (!creativeId) return null

        return {
          conversion: () => ({
            node: $createCreativeLinkNode(
              element.getAttribute("href") || `/creatives/${creativeId}`,
              creativeId,
              {
                rel: element.getAttribute("rel"),
                target: element.getAttribute("target"),
                title: element.getAttribute("title")
              }
            )
          }),
          priority: 2
        }
      }
    }
  }

  static importJSON(serializedNode) {
    return $createCreativeLinkNode(
      serializedNode.url,
      serializedNode.creativeId,
      serializedNode
    ).updateFromJSON(serializedNode)
  }

  exportJSON() {
    return {
      ...super.exportJSON(),
      creativeId: this.getCreativeId(),
      type: "creative-link",
      version: 1
    }
  }

  getCreativeId() {
    return this.getLatest().__creativeId
  }
}

export function $createCreativeLinkNode(url, creativeId, attributes) {
  return $applyNodeReplacement(new CreativeLinkNode(url, creativeId, attributes))
}

export function $isCreativeLinkNode(node) {
  return node instanceof CreativeLinkNode
}
