import { speak } from '../hooks/language'

/** Most tests are about the texts in Turkish. Import this first. */
speak('tr')

/** For one test. */
export const inEnglish = (run: () => unknown) => async () => {
  speak('en')
  try {
    await run()
  } finally {
    speak('tr')
  }
}
