const maxFiles = 1000;
export const maxFileMiB = 125;
const extensions = /\.(?:png|jpe?g|gif|svg|webm|webp|avif)$/i;

export function assetName(filename: string, digest: string) {
  const stem = filename
    .replace(extensions, '')
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-/, '');
  const short = stem.slice(0, 120).replace(/-$/, '');
  // The server reserves image-<id> for adding a version to older uploads.
  if (!short) return `art-${digest.slice(0, 12)}`;
  if (!/[a-z]/.test(short) || /^image-[0-9]+$/.test(short)) {
    return `art-${short.slice(0, 116).replace(/-$/, '')}`;
  }
  return short;
}

export function uploadName(file: File) {
  return `upload${file.name.match(extensions)![0].toLowerCase()}`;
}

function checkCount(count: number, single: boolean) {
  if (single && count !== 1) throw new Error('Choose one file to add a version.');
  if (count > maxFiles) throw new Error('Choose up to 1,000 files at a time. Split larger folders into batches.');
}

// DirectoryReader returns pages. Stopping after its first page silently loses files in large folders.
export async function droppedFiles(data: DataTransfer): Promise<File[]> {
  const files: File[] = [];
  async function read(entry: FileSystemEntry) {
    if (entry.isFile) {
      checkCount(files.length + 1, false);
      files.push(await new Promise<File>((resolve, reject) => (entry as FileSystemFileEntry).file(resolve, reject)));
    } else if (entry.isDirectory) {
      const reader = (entry as FileSystemDirectoryEntry).createReader();
      for (;;) {
        const page = await new Promise<FileSystemEntry[]>((resolve, reject) => reader.readEntries(resolve, reject));
        if (!page.length) break;
        for (const child of page) await read(child);
      }
    }
  }
  // Browsers protect DataTransfer after the event handler returns. Get every handle synchronously.
  const items = Array.from(data.items).filter(item => item.kind === 'file');
  const entries = items.map(item => item.webkitGetAsEntry?.());
  if (!entries.length || !entries.some(Boolean)) return Array.from(data.files);
  for (const entry of entries) {
    if (!entry) throw new Error('Could not read every file. Use the file or folder picker instead.');
    await read(entry);
  }
  return files;
}

export async function identify(files: File[], single: boolean, progress: (message: string) => void) {
  checkCount(files.length, single);
  const unique = new Map<string, File>();
  const skipped: string[] = [];
  if (!crypto.subtle) throw new Error('Open Fairbooru over HTTPS to check files securely.');
  // A digest is also our resume key. Hash one original at a time to bound memory use.
  for (const [i, file] of files.entries()) {
    if (!extensions.test(file.name) || !file.size || file.size > maxFileMiB * 1024 * 1024) {
      skipped.push(file.name);
      continue;
    }
    progress(`Checking file ${i + 1} of ${files.length}…`);
    const hash = await crypto.subtle.digest('SHA-512', await file.arrayBuffer());
    const digest = Array.from(new Uint8Array(hash), value => value.toString(16).padStart(2, '0')).join('');
    if (!unique.has(digest)) unique.set(digest, file);
  }
  return { unique, skipped, repeats: files.length - unique.size - skipped.length };
}
