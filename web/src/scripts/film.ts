/**
 * Plays the film at the top of the page while somebody can see it, moves its timeline, and gives
 * it sound when asked to.
 *
 * It starts by itself and without sound, unless the visitor asks for less motion or for less
 * data. Then it waits for the button, and its timeline can be moved all the same.
 */
import { track } from "./analytics";
import { isCalm, savesData } from "./motion";

function start(root: HTMLElement): void {
  const video = root.querySelector("video");
  const line = root.querySelector<HTMLElement>("[data-film-line]");
  const slider = root.querySelector<HTMLInputElement>("[data-film-position]");
  const toggle = root.querySelector<HTMLButtonElement>("[data-film-toggle]");
  const sound = root.querySelector<HTMLButtonElement>("[data-film-sound]");
  if (!video || !line || !slider || !toggle || !sound) return;

  const name = root.querySelector<HTMLElement>("[data-film-name]");
  const scenes: { at: number; name: string }[] = JSON.parse(
    root.dataset.scenes ?? "[]",
  );
  const length = Number(slider.max);

  // What the visitor wants, which is also what the button goes by. While the film is loading it is
  // wanted and doesn't play yet, and a button that still said Play would stop it.
  let wanted = !isCalm() && !savesData();
  // The film also stops while it is out of sight.
  let visible = false;
  let moving = 0;
  const plays = () => wanted && visible && !document.hidden;

  /** What is to be read about the place `at`, whether the film has got there or not. */
  const tell = (at: number) => {
    line.style.setProperty("--at", String(Math.min(at / length, 1)));
    const scene = scenes.findLast((it) => at >= it.at)?.name ?? "";
    if (name && name.textContent !== scene) name.textContent = scene;
    const seconds = Math.round(at);
    const place = `${seconds} ${seconds === 1 ? "second" : "seconds"}, ${scene}`;
    if (slider.ariaValueText !== place) slider.ariaValueText = place;
  };

  const show = () => {
    slider.value = String(video.currentTime);
    tell(video.currentTime);
  };

  const step = () => {
    show();
    moving = video.paused ? 0 : requestAnimationFrame(step);
  };

  const say = () => {
    toggle.setAttribute("aria-label", wanted ? "Pause" : "Play");
    toggle.toggleAttribute("data-playing", wanted);
    sound.textContent = video.muted ? "Play with sound" : "Sound off";
  };

  const sync = () => {
    if (plays()) {
      video.play().catch((error: DOMException) => {
        // Not when the film went out of sight before it had begun. Otherwise the browser wants a
        // click first, or it can play none of the files.
        if (error.name === "AbortError") return;
        wanted = false;
        say();
      });
    } else {
      video.pause();
    }
    say();
  };

  /** The first frame is a picture of its own, and the film lies over it as soon as it has one to show. */
  const reveal = () => video.toggleAttribute("data-shown", true);

  video.addEventListener("playing", () => {
    reveal();
    if (!moving) step();
  });
  video.addEventListener("seeked", () => {
    reveal();
    show();
  });
  video.addEventListener("pause", () => {
    // By somebody else, such as the media keys.
    if (video.paused && plays()) wanted = false;
    say();
  });
  video.addEventListener("volumechange", say);

  toggle.addEventListener("click", () => {
    wanted = !wanted;
    sync();
    track("film", { action: wanted ? "play" : "pause" });
  });

  sound.addEventListener("click", () => {
    if (video.muted) {
      // From the start, which is the end of a Build. The Drop comes after four seconds.
      video.muted = false;
      video.currentTime = 0;
      wanted = true;
      sync();
    } else {
      video.muted = true;
    }
    track("film", { action: video.muted ? "sound_off" : "sound_on" });
  });

  const seek = () => {
    const at = Number(slider.value);
    // One that nobody has played hasn't loaded anything, and would stay at its first frame.
    if (video.readyState === 0 && video.preload === "none" && video.paused) {
      video.preload = "auto";
      video.load();
    }
    video.currentTime = at;
    tell(at);
  };
  slider.addEventListener("input", seek);
  // By itself a key moves it by a step, which is a tenth of a second. Nobody would see that.
  slider.addEventListener("keydown", (event) => {
    const forward = event.key === "ArrowRight" || event.key === "ArrowUp";
    if (!forward && event.key !== "ArrowLeft" && event.key !== "ArrowDown")
      return;
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    event.preventDefault();
    slider.value = String(Number(slider.value) + (forward ? 1 : -1));
    seek();
  });

  document.addEventListener("visibilitychange", sync);
  new IntersectionObserver(
    ([entry]) => {
      visible = entry.isIntersecting;
      sync();
    },
    { threshold: 0.2 },
  ).observe(video);
  tell(0);
  say();
}

for (const root of document.querySelectorAll<HTMLElement>("[data-film]"))
  start(root);
