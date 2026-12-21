export function escapeHtml(text: string): string {
  return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

export function highlightSay(source: string): string {
  const escaped = escapeHtml(source);
  return escaped.replace(
    /(#.*$)|("(?:\\.|[^"\\])*")|\b(define|with|as|returning|if|else|while|repeat|times|return|let|mutable|be|set|to|say|read|text|stop|break|continue|and|or|not|is|less|greater|than|equal)\b|\b(integer|boolean)\b|\b(\d+)\b/gm,
    (match, comment, stringToken, keyword, typeName, numberToken) => {
      if (comment) return `<span class="tok-comment">${comment}</span>`;
      if (stringToken) return `<span class="tok-string">${stringToken}</span>`;
      if (keyword) return `<span class="tok-key">${keyword}</span>`;
      if (typeName) return `<span class="tok-type">${typeName}</span>`;
      return `<span class="tok-num">${numberToken}</span>`;
    },
  );
}
