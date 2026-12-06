/** @jest-environment jsdom */
import { jest } from '@jest/globals'

const saveLastTopic = jest.fn()
jest.unstable_mockModule('../../../../lib/api/topics', () => ({ saveLastTopic }))

const { saveLastTopicWithTimeout, SAVE_REQUEST_TIMEOUT } = await import('../last_topic_save')

afterEach(() => {
    jest.useRealTimers()
    saveLastTopic.mockReset()
})

test('resolves with the save result and passes an abort signal', async () => {
    saveLastTopic.mockResolvedValue({ success: true })
    await expect(saveLastTopicWithTimeout('42', '5', 'c.1.n')).resolves.toEqual({ success: true })
    expect(saveLastTopic).toHaveBeenCalledWith('42', '5', 'c.1.n', expect.any(AbortSignal))
})

test('a rejected save resolves to null (ambiguous outcome)', async () => {
    saveLastTopic.mockRejectedValue(new Error('offline'))
    await expect(saveLastTopicWithTimeout('42', '5', 'c.1.n')).resolves.toBeNull()
})

test('a hung save is aborted after the timeout and settles once fetch does', async () => {
    jest.useFakeTimers()
    let signal
    saveLastTopic.mockImplementation((_c, _t, _id, abortSignal) => {
        signal = abortSignal
        return new Promise((_, reject) => abortSignal.addEventListener('abort', () => reject(new Error('aborted'))))
    })
    const result = saveLastTopicWithTimeout('42', '5', 'c.1.n')
    jest.advanceTimersByTime(SAVE_REQUEST_TIMEOUT)
    expect(signal.aborted).toBe(true)
    await expect(result).resolves.toBeNull()
})
