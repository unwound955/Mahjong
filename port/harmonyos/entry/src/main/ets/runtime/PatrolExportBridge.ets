// Godot Engine contributors. SPDX-License-Identifier: MIT
// Patrol export bridge for the packaged game.
//
// Godot's OpenHarmony DisplayServer has no native file dialog, so the PCK cannot
// open a "save as" window by itself. The game writes a small request under
// user://patrols_bridge (same directory as ApplicationContext filesDir), this
// bridge picks it up, opens the system DocumentViewPicker.save() UI so the user
// can choose any folder (Downloads, Documents, ...), copies the payload to the
// chosen URI and writes a result file the game polls from GDScript.
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { describe, record } from './Diagnostics';
import { exists } from './FileSystem';

const BRIDGE_DIR: string = 'patrols_bridge';
const REQUEST_FILE: string = 'request.json';
const RESULT_FILE: string = 'result.json';
const POLL_INTERVAL_MS: number = 300;
const USER_CANCEL_CODE: number = 13900042;

interface PatrolRequest {
  id: string;
  name: string;
  payload: string;
}

interface PatrolResult {
  id: string;
  status: string;
  uri: string;
  message: string;
}

export class PatrolExportBridge {
  private filesDir: string;
  private context: common.UIAbilityContext;
  private timer: number = -1;
  private busy: boolean = false;

  constructor(context: common.UIAbilityContext, filesDir: string) {
    this.context = context;
    this.filesDir = filesDir;
  }

  start(): void {
    if (this.timer !== -1) { return; }
    this.timer = setInterval(() => this.poll(), POLL_INTERVAL_MS);
  }

  stop(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private bridgeDir(): string {
    return `${this.filesDir}/${BRIDGE_DIR}`;
  }

  private poll(): void {
    if (this.busy) { return; }
    const dir = this.bridgeDir();
    const requestPath = `${dir}/${REQUEST_FILE}`;
    if (!exists(requestPath)) { return; }
    let request: PatrolRequest | undefined = undefined;
    try {
      request = JSON.parse(fs.readTextSync(requestPath)) as PatrolRequest;
    } catch (error) {
      record(`patrol bridge: bad request: ${describe(error as BusinessError)}`);
    }
    // Consume the request first so a malformed or duplicate file is never
    // handled twice (the game detects pickup by this file disappearing).
    try {
      fs.unlinkSync(requestPath);
    } catch (error) {
      record(`patrol bridge: unlink request failed: ${describe(error as BusinessError)}`);
    }
    if (request === undefined || typeof request.id !== 'string' || typeof request.name !== 'string' ||
      typeof request.payload !== 'string' || request.id.length === 0) {
      return;
    }
    this.busy = true;
    this.handle(dir, request).finally(() => {
      this.busy = false;
    });
  }

  private async handle(dir: string, request: PatrolRequest): Promise<void> {
    const payloadPath = `${dir}/${request.payload}`;
    record(`patrol bridge: request id=${request.id} name=${request.name}`);
    if (!exists(payloadPath)) {
      this.writeResult(dir, { id: request.id, status: 'error', uri: '', message: 'missing_payload' });
      return;
    }
    let uris: Array<string> = [];
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [request.name];
      options.fileSuffixChoices = ['.jsonl'];
      const documentPicker = new picker.DocumentViewPicker(this.context);
      uris = await documentPicker.save(options);
    } catch (error) {
      const cause = error as BusinessError;
      const message = `${cause.code ?? ''} ${cause.message ?? ''}`.trim();
      const cancelled = cause.code === USER_CANCEL_CODE || /cancel/i.test(message);
      record(`patrol bridge: picker ${cancelled ? 'cancelled' : 'failed'}: ${message}`);
      this.writeResult(dir, {
        id: request.id,
        status: cancelled ? 'cancel' : 'error',
        uri: '',
        message: message,
      });
      this.removeQuietly(payloadPath);
      return;
    }
    if (uris.length === 0 || uris[0].length === 0) {
      record('patrol bridge: picker returned no uri');
      this.writeResult(dir, { id: request.id, status: 'cancel', uri: '', message: '' });
      this.removeQuietly(payloadPath);
      return;
    }
    const uri = uris[0];
    try {
      const text = fs.readTextSync(payloadPath);
      const target = fs.openSync(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(target.fd, text);
      } finally {
        fs.closeSync(target);
      }
      record(`patrol bridge: wrote ${text.length} chars to ${uri}`);
      this.writeResult(dir, { id: request.id, status: 'ok', uri: uri, message: '' });
    } catch (error) {
      const cause = error as BusinessError;
      record(`patrol bridge: write failed: ${describe(cause)}`);
      this.writeResult(dir, {
        id: request.id,
        status: 'error',
        uri: '',
        message: `${cause.code ?? ''} ${cause.message ?? ''}`.trim(),
      });
    }
    this.removeQuietly(payloadPath);
  }

  private writeResult(dir: string, result: PatrolResult): void {
    const resultPath = `${dir}/${RESULT_FILE}`;
    const tempPath = `${dir}/${RESULT_FILE}.tmp`;
    try {
      const file = fs.openSync(tempPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, JSON.stringify(result));
      } finally {
        fs.closeSync(file);
      }
      if (exists(resultPath)) { fs.unlinkSync(resultPath); }
      fs.renameSync(tempPath, resultPath);
    } catch (error) {
      record(`patrol bridge: result write failed: ${describe(error as BusinessError)}`);
    }
  }

  private removeQuietly(path: string): void {
    try {
      if (exists(path)) { fs.unlinkSync(path); }
    } catch (error) {
      record(`patrol bridge: cleanup failed: ${describe(error as BusinessError)}`);
    }
  }
}