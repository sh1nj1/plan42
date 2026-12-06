/**
 * @jest-environment jsdom
 */
import { Application } from "@hotwired/stimulus"
import { jest } from "@jest/globals"

const copyTextToClipboard = jest.fn()
jest.unstable_mockModule("../../utils/clipboard", () => ({ copyTextToClipboard }))
const { default: CopyLinkController } = await import("../copy_link_controller")

describe("CopyLinkController", () => {
  let application

  async function mount(copiedLabel = "Copied!") {
    document.body.innerHTML = `
      <button data-controller="copy-link" data-action="copy-link#copy"
              data-copy-link-url-value="https://example.com/t/abc"
              data-copy-link-copied-label-value="${copiedLabel}">Copy share link</button>`
    application = Application.start()
    application.register("copy-link", CopyLinkController)
    await Promise.resolve()
    return document.querySelector("button")
  }

  function controllerFor(button) {
    return application.getControllerForElementAndIdentifier(button, "copy-link")
  }

  afterEach(() => {
    application?.stop()
    jest.useRealTimers()
    copyTextToClipboard.mockReset()
  })

  it("copies the url and briefly shows the copied label", async () => {
    jest.useFakeTimers()
    copyTextToClipboard.mockResolvedValue()
    const button = await mount()
    const event = { preventDefault: jest.fn() }

    await controllerFor(button).copy(event)

    expect(event.preventDefault).toHaveBeenCalled()
    expect(copyTextToClipboard).toHaveBeenCalledWith("https://example.com/t/abc")
    expect(button.textContent).toBe("Copied!")
    jest.advanceTimersByTime(2000)
    expect(button.textContent).toBe("Copy share link")
  })

  it("restores the original label after repeated clicks", async () => {
    jest.useFakeTimers()
    copyTextToClipboard.mockResolvedValue()
    const button = await mount()
    const event = { preventDefault: jest.fn() }

    await controllerFor(button).copy(event)
    jest.advanceTimersByTime(1000)
    await controllerFor(button).copy(event)
    expect(button.textContent).toBe("Copied!")

    jest.advanceTimersByTime(1000)
    expect(button.textContent).toBe("Copied!")
    jest.advanceTimersByTime(1000)
    expect(button.textContent).toBe("Copy share link")
  })

  it("keeps the label when no copied label is configured", async () => {
    copyTextToClipboard.mockResolvedValue()
    const button = await mount("")

    await controllerFor(button).copy({ preventDefault() {} })

    expect(button.textContent).toBe("Copy share link")
  })

  it("falls back to a prompt when copying fails", async () => {
    copyTextToClipboard.mockRejectedValue(new Error("denied"))
    window.prompt = jest.fn()
    const button = await mount()

    await controllerFor(button).copy({ preventDefault() {} })

    expect(window.prompt).toHaveBeenCalledWith("", "https://example.com/t/abc")
  })
})
