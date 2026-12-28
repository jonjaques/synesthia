/**
 * The wall of visualizers: a picture moves while the pointer is on it, and a click opens it large
 * in the viewer, where the arrow keys go on to the next one, as in the app's own gallery.
 *
 * Where nothing can point, the large picture in the middle of the screen moves. The small ones don't,
 * because whoever scrolls past all of them would load all of the loops.
 *
 * Each picture is a link to its still, so everything but a plain click stays the browser's.
 */
import { track } from "./analytics";
import { cannotPoint, isCalm, letGoOf, loopOf, savesData } from "./motion";

const pictures = [
  ...document.querySelectorAll<HTMLAnchorElement>("a[data-visualizer]"),
];
const dialog = document.querySelector<HTMLDialogElement>("[data-viewer]");

/* ------------------------------------------------- one of them in motion */

let moving: { picture: HTMLElement; video: HTMLVideoElement } | undefined;

function stop(picture = moving?.picture): void {
  if (!moving || moving.picture !== picture) return;
  const { video } = moving;
  moving = undefined;
  letGoOf(video);
}

function move(picture: HTMLElement): void {
  if (moving?.picture === picture || isCalm() || savesData()) return;
  stop();
  const video = loopOf(picture);
  moving = { picture, video };
  picture.append(video);
  video.play().catch(() => {
    if (moving?.video === video) stop(picture);
  });
}

for (const picture of pictures) {
  picture.addEventListener("pointerenter", (event) => {
    if (event.pointerType === "mouse") move(picture);
  });
  picture.addEventListener("pointerleave", () => {
    if (picture !== middle) stop(picture);
  });
}

/** The large picture that is in the middle of the screen, if nothing can point. */
let middle: HTMLElement | undefined;
let rest = 0;

/** Not those that share a row, on a phone as on a tablet. */
const isLarge = (picture: Element): boolean =>
  picture.clientWidth > (picture.closest(".wall")?.clientWidth ?? 0) * 0.55;

const watcher = new IntersectionObserver(
  (entries) => {
    for (const { target, isIntersecting } of entries) {
      if (!(target instanceof HTMLElement)) continue;
      if (isIntersecting && cannotPoint() && isLarge(target)) middle = target;
      else if (!isIntersecting && middle === target) {
        middle = undefined;
        stop(target);
      }
    }
    // Nobody who flings the page past it wants to load it.
    window.clearTimeout(rest);
    rest = window.setTimeout(() => {
      if (middle && !dialog?.open) move(middle);
    }, 300);
  },
  { rootMargin: "-45% 0px" },
);
for (const picture of pictures) watcher.observe(picture);

/* --------------------------------------------------------------- the viewer */

function startViewer(dialog: HTMLDialogElement): void {
  const still = dialog.querySelector<HTMLImageElement>("[data-viewer-still]");
  const name = dialog.querySelector<HTMLElement>("[data-viewer-name]");
  const line = dialog.querySelector<HTMLElement>("[data-viewer-line]");
  const play = dialog.querySelector<HTMLButtonElement>("[data-viewer-play]");
  if (!still || !name || !line || !play) return;

  let index = 0;
  let video: HTMLVideoElement | undefined;

  const say = () => {
    play.textContent = !video || video.paused ? "Play" : "Pause";
  };

  const show = (next: number) => {
    index = (next + pictures.length) % pictures.length;
    const picture = pictures[index];
    const small = picture.querySelector("img");
    // The copy that the page has already, and the large one as soon as it is there.
    still.src = small?.currentSrc || picture.href;
    still.alt = small?.alt ?? "";
    const large = new Image();
    large.src = picture.href;
    large
      .decode()
      .then(() => {
        if (pictures[index] === picture && dialog.open)
          still.src = picture.href;
      })
      .catch(() => {});

    name.textContent = picture.dataset.name ?? "";
    line.textContent = picture.dataset.line ?? "";

    if (video) letGoOf(video);
    const mine = loopOf(picture);
    video = mine;
    still.after(mine);
    mine.addEventListener("playing", say);
    mine.addEventListener("pause", say);
    if (!isCalm() && !savesData()) mine.play().catch(say);
    say();
  };

  document.addEventListener("click", (event) => {
    if (event.defaultPrevented || event.button !== 0) return;
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey)
      return;
    const target = event.target;
    if (!(target instanceof Element)) return;
    const picture = target.closest<HTMLAnchorElement>("a[data-visualizer]");
    if (!picture) return;

    event.preventDefault();
    stop();
    // In this order, so that the dialog is announced with its name.
    show(pictures.indexOf(picture));
    dialog.showModal();
    track("select_visualizer", {
      visualizer: picture.dataset.visualizer ?? "",
      method: "wall",
    });
  });

  const go = (by: number, method: string) => {
    show(index + by);
    track("select_visualizer", {
      visualizer: pictures[index].dataset.visualizer ?? "",
      method,
    });
  };

  for (const button of dialog.querySelectorAll<HTMLButtonElement>(
    "[data-viewer-step]",
  )) {
    button.addEventListener("click", () =>
      go(Number(button.dataset.viewerStep), "button"),
    );
  }
  dialog.addEventListener("keydown", (event) => {
    if (event.key === "ArrowRight") go(1, "keyboard");
    else if (event.key === "ArrowLeft") go(-1, "keyboard");
    else return;
    event.preventDefault();
  });

  play.addEventListener("click", () => {
    if (!video) return;
    if (video.paused) video.play().catch(say);
    else video.pause();
  });
  dialog
    .querySelector("[data-viewer-close]")
    ?.addEventListener("click", () => dialog.close());
  // Beside the picture there is nothing but the dialog itself.
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) dialog.close();
  });
  dialog.addEventListener("close", () => {
    // This comes a frame after the closing, and by then somebody may have opened another one.
    if (dialog.open) return;
    if (video) letGoOf(video);
    video = undefined;
    still.removeAttribute("src");
    // Where one was, if one went on from there.
    pictures[index].focus();
    if (middle) move(middle);
  });
}

if (dialog) {
  startViewer(dialog);
  for (const picture of pictures) picture.ariaHasPopup = "dialog";
}
