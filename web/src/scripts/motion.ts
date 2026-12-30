/** What the visitor has asked for, looked up each time because both can change. */

const calm = window.matchMedia("(prefers-reduced-motion: reduce)");

export const isCalm = (): boolean => calm.matches;

/** Only Chromium says so. */
export function savesData(): boolean {
  const { connection } = navigator as Navigator & {
    connection?: { saveData?: boolean };
  };
  return connection?.saveData === true;
}

/** Whether there is nothing to point with, as on a phone or a tablet. */
export const cannotPoint = (): boolean =>
  window.matchMedia("(hover: none)").matches;

/**
 * A loop out of the files that a picture on the wall names. It has no sound, and it can't be seen
 * before it plays. Then it lies over the picture, whose moment is its first frame.
 */
export function loopOf(picture: HTMLElement): HTMLVideoElement {
  const video = document.createElement("video");
  Object.assign(video, { muted: true, loop: true, playsInline: true });
  video.setAttribute("aria-hidden", "true");
  video.addEventListener("playing", () => video.setAttribute("data-shown", ""));
  for (const [src, codecs] of [
    [picture.dataset.av1, "av01.0.04M.10"],
    [picture.dataset.hevc, "hvc1.2.4.L93.B0"],
  ]) {
    if (!src) continue;
    const source = document.createElement("source");
    source.src = src;
    source.type = `video/mp4; codecs="${codecs}"`;
    video.append(source);
  }
  return video;
}

/** Takes a loop off the page, and stops what is still being loaded of it. */
export function letGoOf(video: HTMLVideoElement): void {
  video.remove();
  video.replaceChildren();
  video.load();
}
