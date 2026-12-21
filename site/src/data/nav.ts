export type DocLink = {
  slug: string;
  title: string;
  description: string;
};

export type NavGroup = {
  label: string;
  items: DocLink[];
};

export const repoUrl = 'https://github.com/01010011-01100001-01111001/Say';
export const releaseUrl = `${repoUrl}/releases/tag/v0.1.0-beta`;
export const base = import.meta.env.BASE_URL.endsWith('/')
  ? import.meta.env.BASE_URL
  : `${import.meta.env.BASE_URL}/`;

export const navGroups: NavGroup[] = [
  {
    label: 'Getting started',
    items: [
      {
        slug: 'language/core-v0.1',
        title: 'Core language spec',
        description: 'Lexical rules, grammar, types, and runtime semantics for SAY v0.1.',
      },
      {
        slug: 'architecture/overview',
        title: 'Compiler overview',
        description: 'Pipeline, component contracts, verification, and native strategy.',
      },
      {
        slug: 'packaging',
        title: 'Installers & packages',
        description: 'Linux, Arch, and Windows installers plus release artifacts.',
      },
    ],
  },
  {
    label: 'Architecture',
    items: [
      {
        slug: 'architecture/type-system',
        title: 'Type system & memory',
        description: 'Exact types, logical resource accounting, and the arena model.',
      },
      {
        slug: 'architecture/execution-flows',
        title: 'Execution flows',
        description: 'How human source and Agent IR converge at Typed HIR.',
      },
      {
        slug: 'architecture/implementation-roadmap',
        title: 'Implementation roadmap',
        description: 'Milestones M0–M8 and their entry gates.',
      },
      {
        slug: 'architecture/lexer-parser-test-vectors',
        title: 'Lexer/parser fixtures',
        description: 'Normative LEX, GR, INT, and RES test vectors.',
      },
      {
        slug: 'architecture/audit-resolution-m0',
        title: 'M0 audit resolution',
        description: 'Dispositions for audit findings AUD-01 through AUD-21.',
      },
      {
        slug: 'architecture/g4-backend-decision',
        title: 'G4 backend decision',
        description: 'Generated-Zig safety, isolation, and sandboxed builds.',
      },
      {
        slug: 'architecture/g5-cost-model',
        title: 'G5 cost model',
        description: 'Optimization benefit, budgets, and benchmark workloads.',
      },
      {
        slug: 'architecture/branch01-assessment',
        title: 'BRANCH-01 assessment',
        description: 'Why literal-branch simplification is deferred by measurement.',
      },
    ],
  },
  {
    label: 'Agent IR',
    items: [
      {
        slug: 'agent-ir/design-v0.1',
        title: 'Agent IR design',
        description: 'Structured JSON operations, spans, limits, and host envelopes.',
      },
      {
        slug: 'agent-ir/gates-decision-record',
        title: 'G1–G3 gate decisions',
        description: 'Schema, identifier stability, permissions, and version governance.',
      },
      {
        slug: 'agent-ir/wire-api-decision',
        title: 'Wire API decision',
        description: 'JSON Lines over stdio for the `say serve` protocol.',
      },
    ],
  },
  {
    label: 'Decisions',
    items: [
      {
        slug: 'architecture/decisions/0001-zig-compiler-language',
        title: 'ADR-0001 · Zig compiler',
        description: 'Implement the SAY compiler in Zig.',
      },
      {
        slug: 'architecture/decisions/0002-native-backend-strategy',
        title: 'ADR-0002 · Native backend',
        description: 'Initial native backend strategy.',
      },
      {
        slug: 'architecture/decisions/0003-agent-ir-format',
        title: 'ADR-0003 · Agent IR format',
        description: 'Public JSON format with structured operations.',
      },
      {
        slug: 'architecture/decisions/0004-internal-ir-architecture',
        title: 'ADR-0004 · Internal IR',
        description: 'Typed HIR first; ICIR at M4.',
      },
      {
        slug: 'architecture/decisions/0005-reference-interpreter',
        title: 'ADR-0005 · Reference interpreter',
        description: 'Reference semantics first over Typed HIR.',
      },
      {
        slug: 'architecture/decisions/0006-memory-model',
        title: 'ADR-0006 · Memory model',
        description: 'Value semantics, mutability, and host-managed allocation.',
      },
      {
        slug: 'architecture/decisions/0007-optimization-verification',
        title: 'ADR-0007 · Optimization verification',
        description: 'Verify, whitelist, and report every transform.',
      },
    ],
  },
  {
    label: 'Testing & operations',
    items: [
      {
        slug: 'diagnostics-catalogue',
        title: 'Diagnostic catalogue',
        description: 'Every stable SAY-* code across lexer, parser, checker, validator, ICIR, and wire.',
      },
      {
        slug: 'benchmarking',
        title: 'Benchmark report',
        description: 'G5 workloads, baselines, measured record, and reproducible methodology.',
      },
    ],
  },
  {
    label: 'Project',
    items: [
      {
        slug: 'project/BETA-CRITERIA',
        title: 'Beta criteria report',
        description: 'Evidence for M8 beta readiness and known non-blocking caveats.',
      },
      {
        slug: 'project/ROADMAP',
        title: 'Project roadmap',
        description: 'Coordination-level plan for M0–M8 and dependency summary.',
      },
      {
        slug: 'project/STATUS',
        title: 'Project status',
        description: 'Current snapshot of milestones, work, decisions, and next steps.',
      },
      {
        slug: 'project/RELEASE-CHECKLIST',
        title: 'Release checklist',
        description: 'Required gates and artifacts for every beta or release tag.',
      },
      {
        slug: 'project/VERSIONING',
        title: 'Versioning policy',
        description: 'Compiler, Agent IR, wire, and diagnostic-code versioning rules.',
      },
    ],
  },
];

export const flatDocs = navGroups.flatMap((group) =>
  group.items.map((item) => ({ ...item, group: group.label })),
);

export function findDoc(slug: string) {
  return flatDocs.find((doc) => doc.slug === slug);
}

export function docHref(slug: string) {
  return `${base}docs/${slug}/`;
}

export function withBase(path: string) {
  return `${base}${path.replace(/^\/+/, '')}`;
}
