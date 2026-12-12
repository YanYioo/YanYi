import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';

export interface Message {
  id: string;
  name: string;
  mine: boolean;
  file: boolean;
  delivered: boolean;
}

interface Inbox {
  items: Message[];
}

const MAX_BYTES = 8 * 1024 * 1024;

function newId(): string {
  const bytes = cryptoFramework.createRandom().generateRandomSync(24).data;
  let key = '';
  for (let i = 0; i < bytes.length; i++) {
    key += bytes[i].toString(16).padStart(2, '0');
  }
  return key;
}

export class Transfer {
  private base: string = '';
  private cookie: string = '';
  private key: string = newId();

  private async request(path: string, method: http.RequestMethod, headers: Record<string, string>,
    body: string | ArrayBuffer = '', binary: boolean = false): Promise<http.HttpResponse> {
    const client = http.createHttp();
    try {
      if (this.cookie.length > 0) headers['Cookie'] = this.cookie;
      const options: http.HttpRequestOptions = {
        method: method, header: headers, connectTimeout: 6000, readTimeout: 30000,
        usingCache: false, maxLimit: MAX_BYTES,
        expectDataType: binary ? http.HttpDataType.ARRAY_BUFFER : http.HttpDataType.STRING
      };
      if (method === http.RequestMethod.POST) options.extraData = body;
      const result = await client.request(this.base + path, options);
      if (result.responseCode < 200 || result.responseCode >= 300) {
        throw new Error('请求失败 ' + result.responseCode);
      }
      return result;
    } finally {
      client.destroy();
    }
  }

  async connect(link: string): Promise<void> {
    const parts = /^http:\/\/((?:10|192\.168|172\.(?:1[6-9]|2[0-9]|3[01]))(?:\.\d{1,3}){2,3}):(\d{1,5})\/#([A-Za-z0-9_-]{32})$/.exec(link.trim());
    if (!parts || Number(parts[2]) < 1 || Number(parts[2]) > 65535) throw new Error('请使用局域网 IPv4 邀请链接');
    const octets = parts[1].split('.');
    if (octets.length !== 4 || octets.some((s: string) => Number(s) > 255 || Number(s).toString() !== s)) {
      throw new Error('IPv4 地址无效');
    }
    this.base = 'http://' + parts[1] + ':' + parts[2];
    this.cookie = '';
    const headers: Record<string, string> = { 'x-invite': parts[3], 'x-browser': this.key };
    const response = await this.request('/join?name=HarmonyOS', http.RequestMethod.POST, headers);
    const match = /yy_session=[A-Za-z0-9_-]{32}/.exec(response.cookies);
    if (!match) throw new Error('未收到会话信息');
    this.cookie = match[0];
  }

  async list(): Promise<Message[]> {
    const headers: Record<string, string> = {};
    const response = await this.request('/items', http.RequestMethod.GET, headers);
    const inbox = JSON.parse(response.result as string) as Inbox;
    return inbox.items;
  }

  async send(text: string): Promise<void> {
    const headers: Record<string, string> = {
      'x-yanyi': '1', 'x-operation': newId(), 'Content-Type': 'text/plain; charset=utf-8'
    };
    await this.request('/text', http.RequestMethod.POST, headers, text.trim());
  }

  async upload(): Promise<void> {
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    const paths = await new picker.DocumentViewPicker().select(options);
    if (paths.length === 0) return;
    const uri = paths[0];
    const file = await fs.open(uri, fs.OpenMode.READ_ONLY);
    try {
      const size = (await fs.stat(file.fd)).size;
      if (size > MAX_BYTES) throw new Error('文件超过 8 MiB');
      const data = new ArrayBuffer(size);
      if (size > 0 && await fs.read(file.fd, data) !== size) throw new Error('未完整读取文件');
      const name = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
      const headers: Record<string, string> = {
        'x-yanyi': '1', 'x-operation': newId(), 'Content-Type': 'application/octet-stream'
      };
      await this.request('/upload?name=' + encodeURIComponent(name), http.RequestMethod.POST, headers, data);
    } finally {
      await fs.close(file);
    }
  }

  async save(item: Message): Promise<void> {
    const headers: Record<string, string> = {};
    const response = await this.request('/file?id=' + encodeURIComponent(item.id), http.RequestMethod.GET, headers, '', true);
    const data = response.result as ArrayBuffer;
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [item.name.replace(/[\\/:*?"<>|]/g, '_')];
    const files = await new picker.DocumentViewPicker().save(options);
    if (files.length === 0) return;
    const file = await fs.open(files[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      if (data.byteLength && await fs.write(file.fd, data) !== data.byteLength) throw new Error('文件未完整保存');
    } finally {
      await fs.close(file);
    }
    if (!item.mine) await this.ack(item.id);
  }

  async ack(id: string): Promise<void> {
    const headers: Record<string, string> = { 'x-yanyi': '1' };
    await this.request('/ack?ids=' + encodeURIComponent(id), http.RequestMethod.POST, headers);
  }
}
