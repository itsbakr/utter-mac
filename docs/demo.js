// Keep these pairs in sync with Tests/UtterCoreTests/Fixtures/cleanup_fixtures.json.
// The page only compares the selected option with the fixture. No speech or model runs here.
const cases = [
  {
    input: "I said that that was fine.", focus: "that that",
    expected: "I said that that was fine.", other: "I said that was fine.",
    why: "Both versions work. Yapnip keeps the first “that” because it introduces a clause. The second points to what was fine."
  },
  {
    input: "Send the the deck to to Sarah.", focus: "the the deck to to",
    expected: "Send the deck to Sarah.", other: "Send the the deck to to Sarah.",
    why: "These are stumbles. One “the” and one “to” are enough."
  },
  {
    input: "The gap is 5 mm wide.", focus: "5 mm",
    expected: "The gap is 5 mm wide.", other: "The gap is 5 wide.",
    why: "After a number, “mm” is a unit of length. Removing it would lose information."
  }
];
const get = id => document.getElementById(id);
const steps = document.querySelectorAll(".steps i");
let index = 0;
let score = 0;

function showCase() {
  const example = cases[index];
  get("round").hidden = false;
  get("result").hidden = true;
  get("count").textContent = "Dictation · " + (index + 1) + " of " + cases.length;
  get("next").hidden = true;
  get("reason").textContent = "";
  get("answers").replaceChildren();
  const [before, after] = example.input.split(example.focus);
  const highlight = document.createElement("mark");
  highlight.textContent = example.focus;
  get("spoken").replaceChildren("“" + before, highlight, after + "”");
  steps.forEach((step, i) => step.classList.toggle("filled", i <= index));
  const choices = [example.expected, example.other];
  if (index !== 1) choices.reverse();
  for (const text of choices) {
    const button = document.createElement("button");
    button.textContent = text;
    button.addEventListener("click", () => answer(text, button));
    get("answers").append(button);
  }
}

function answer(text, button) {
  const example = cases[index];
  const matches = text === example.expected;
  if (matches) score++;
  for (const option of get("answers").children) {
    option.disabled = true;
    if (option.textContent === example.expected) option.classList.add("match");
  }
  if (!matches) button.classList.add("miss");
  get("reason").textContent = (matches ? "That matches. " : "Yapnip chose differently. ") + example.why;
  get("next").textContent = index === cases.length - 1 ? "See result →" : "Next sentence →";
  get("next").hidden = false;
  get("next").focus();
}

get("next").onclick = () => {
  index++;
  if (index < cases.length) {
    showCase();
  } else {
    get("round").hidden = true;
    get("result").hidden = false;
    get("count").textContent = "Cleanup challenge";
    get("spoken").textContent = "You matched " + score + " of " + cases.length + " tests.";
    get("share").textContent = "Copy result and link";
    get("fallback").hidden = true;
  }
  get("spoken").focus();
};

get("reset").onclick = () => {
  score = index = 0;
  get("fallback").hidden = true;
  get("share").textContent = "Copy challenge link";
  showCase();
  get("spoken").focus();
};

get("share").onclick = async () => {
  const link = document.querySelector('link[rel="canonical"]').href;
  const finished = index === cases.length;
  const text = finished ? `I matched ${score}/${cases.length} of Yapnip’s dictation tests. Try the same three sentences. ${link}` : link;
  try {
    await navigator.clipboard.writeText(text);
    get("share").textContent = "Copied!";
    setTimeout(() => {
      get("share").textContent = index === cases.length ? "Copy result and link" : "Copy challenge link";
    }, 2000);
  } catch {
    const field = get("fallback");
    field.value = text;
    field.hidden = false;
    field.focus();
    field.select();
  }
};

// A stylized waveform, independent of the fictional test sentences.
const wave = document.querySelector(".wave");
for (let i = 0; i < 71; i++) {
  const bar = document.createElement("i");
  bar.style.height = (19 + 68 * Math.abs(Math.sin(i * 0.21) * Math.cos(i * 0.56))) + "%";
  wave.append(bar);
}
// A local review copy must not share a link to an unpublished site.
get("share").hidden = location.protocol === "file:";
showCase();
