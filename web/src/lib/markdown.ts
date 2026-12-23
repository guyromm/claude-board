// Is this text written in Markdown? (guy 12-23: render correspondence as Markdown.) Messages and task notes come both ways:
// one with any Markdown mark is rendered by Md, everything else stays exactly as typed (Body), so aligned columns and
// pasted terminal output keep their shape.
const STRONG = /(^|\n)#{1,4} \S|\*\*[^*\n]+\*\*|(^|\n)```|\[[^\]\n]+\]\(https?:\/\/|(^|\n)\|?[ :-]*-{2,}[ :-]*\|[ :|-]*(\n|$)/;
const LIGHT = /`[^`\n]+`|(^|\n)\s*([-*]|\d+\.) \S/;
const ALIGNED = /\S {3,}\S/;
export const looksMarkdown = (t: string) => STRONG.test(t) || (LIGHT.test(t) && !ALIGNED.test(t));
