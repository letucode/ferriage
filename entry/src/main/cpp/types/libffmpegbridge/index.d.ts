export const version: () => string;
export const configuration: () => string;
export const probe: (url: string, headers: string) => Promise<string>;
export const codecCapabilities: () => Promise<string>;
export const startJob: (jobId: string, inputUrl: string, outputPath: string,
  options: string, headers: string) => Promise<boolean>;
export const progress: (jobId: string) => number;
export const state: (jobId: string) => string;
export const cancel: (jobId: string) => void;
