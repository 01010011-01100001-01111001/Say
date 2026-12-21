import type { APIRoute } from 'astro';
import { getCollection } from 'astro:content';
import { findDoc } from '../data/nav';

function plainText(markdown: string): string {
  return markdown
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/`([^`]+)`/g, '$1')
    .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
    .replace(/^#{1,6}\s+/gm, '')
    .replace(/[>*_|~]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export const GET: APIRoute = async () => {
  const entries = await getCollection('docs');
  const index = entries.map((entry) => {
    const slug = entry.id.replace(/\.md$/, '');
    const body = entry.body ?? '';
    const meta = findDoc(slug);
    const title =
      meta?.title ??
      body
        .split('\n')
        .find((line) => line.startsWith('# '))
        ?.replace(/^#\s+/, '')
        .trim() ??
      slug;
    const headings = Array.from(body.matchAll(/^#{2,4}\s+(.+)$/gm)).map((match) =>
      match[1].replace(/[*`]/g, '').trim(),
    );
    const text = plainText(body);
    return {
      slug,
      title,
      group: meta?.group ?? 'Documentation',
      headings,
      excerpt: text.slice(0, 280),
    };
  });

  return new Response(JSON.stringify(index), {
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
    },
  });
};
