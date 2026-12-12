import { Message, Transfer } from './Transfer';

@Entry
@Component
struct Index {
  @State private link: string = '';
  @State private text: string = '';
  @State private status: string = '请粘贴言易网页助手的局域网 IPv4 邀请链接';
  @State private online: boolean = false;
  @State private busy: boolean = false;
  @State private messages: Message[] = [];
  private client: Transfer = new Transfer();
  private refreshing: boolean = false;
  private timer: number = -1;
  private scroller: Scroller = new Scroller();

  onPageShow(): void {
    this.timer = setInterval(() => {
      if (this.online && !this.busy && !this.refreshing) this.refresh();
    }, 3000);
  }

  onPageHide(): void {
    clearInterval(this.timer);
  }

  private async refresh(): Promise<void> {
    if (this.refreshing) return;
    this.refreshing = true;
    const current = this.client;
    try {
      const list = await current.list();
      if (!this.online || current !== this.client) return;
      const changed = list.length > this.messages.length;
      this.messages = list;
      if (changed) this.scroller.scrollEdge(Edge.Bottom);
      for (let item of list) {
        if (!item.mine && !item.file && !item.delivered) await current.ack(item.id);
      }
      this.status = '已连接 · 单个文件上限 8 MiB';
    } catch {
      if (this.online && current === this.client) this.status = '刷新失败，请检查同一局域网内的连接';
    } finally {
      this.refreshing = false;
    }
  }

  private async perform(action: string, item?: Message): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      if (action === 'join') {
        await this.client.connect(this.link);
        this.online = true;
        this.link = '';
      } else if (action === 'send') {
        await this.client.send(this.text);
        this.text = '';
      } else if (action === 'upload') {
        await this.client.upload();
      } else if (action === 'save' && item) {
        await this.client.save(item);
      }
      await this.refresh();
    } catch {
      this.status = this.online ? '操作未完成，请检查连接与文件大小' : '无法连接，请检查地址、邀请码和网络';
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Text('言易').fontSize(25).fontColor(Color.White).fontWeight(FontWeight.Bold)
        Blank()
        if (this.online) {
          Button('断开').backgroundColor('#232327').enabled(!this.busy).onClick(() => {
            this.online = false;
            this.messages = [];
            this.text = '';
            this.client = new Transfer();
            this.status = '已断开';
          })
        }
      }.width('100%')
      Text(this.status).fontSize(14).fontColor('#A2ADB6').width('100%')
      if (!this.online) {
        TextInput({ text: this.link, placeholder: 'http://192.168…' })
          .onChange((v: string) => { this.link = v; }).backgroundColor('#1C1C20').fontColor(Color.White)
        Text('仅在可信局域网使用。网页助手使用 HTTP 明文传输。')
          .fontSize(13).fontColor('#CFB77D').width('100%')
        Button('连接').width('100%').enabled(!this.busy && this.link.length > 0)
          .onClick(() => { this.perform('join'); })
      } else {
        List({ space: 10, scroller: this.scroller }) {
          ForEach(this.messages, (item: Message) => {
            ListItem() {
              Row() {
                if (item.file) {
                  Button('保存 · ' + item.name).enabled(!this.busy).onClick(() => { this.perform('save', item); })
                } else {
                  Text(item.name).fontColor(Color.White).copyOption(CopyOptions.LocalDevice)
                    .padding(12).backgroundColor(item.mine ? '#17513C' : '#222328').borderRadius(12)
                }
              }.width('100%').justifyContent(item.mine ? FlexAlign.End : FlexAlign.Start)
            }
          }, (item: Message) => item.id)
        }.layoutWeight(1).width('100%')
        Row({ space: 6 }) {
          Button('文件').enabled(!this.busy).onClick(() => { this.perform('upload'); })
          TextInput({ text: this.text, placeholder: '输入消息' }).layoutWeight(1)
            .backgroundColor('#1C1C20').fontColor(Color.White).enabled(!this.busy)
            .onChange((v: string) => { this.text = v; })
          Button('发送').enabled(!this.busy && this.text.trim().length > 0)
            .onClick(() => { this.perform('send'); })
        }.width('100%')
      }
    }.width('100%').height('100%').backgroundColor(Color.Black).padding(16)
  }
}
