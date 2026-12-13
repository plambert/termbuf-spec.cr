require "./spec_helper"

# A style drawn through the real terminal, read back from the emulator, and
# compared with what `Session#look` predicts for it. Each example paints, so
# the comparison covers the encoder's narrowing and the emulator's palette
# rather than either one alone.
Spectator.describe TermBuf::Spec::Look do
  alias Style = TermBuf::Style
  alias Color = TermBuf::Color
  alias Look = TermBuf::Spec::Look

  # Paints "mark" in *style* and returns the cell it starts in.
  def drawn(session : TermBuf::Spec::Session, style : Style) : TermBuf::Spec::Cell
    session.terminal.write 2, 1, "mark", style
    session.terminal.paint
    session.screen.cell_at "mark"
  end

  def palette(session : TermBuf::Spec::Session, index : Int32) : TermBuf::Spec::Color
    session.emulator.palette[index]
  end

  def open(capabilities : TermBuf::Capabilities? = nil, & : TermBuf::Spec::Session ->)
    TermBuf::Spec::Session.open columns: 20, rows: 4, capabilities: capabilities do |session|
      yield session
    end
  end

  it "reports nil for the default colours" do
    open do |session|
      cell = drawn session, Style::DEFAULT

      expect(cell.look).to eq session.look(Style::DEFAULT)
      expect(cell.look.default?).to be_true
      expect(session.shown(Color.default)).to be_nil
    end
  end

  it "resolves indexed colours in the 16 and 256 ranges through the palette" do
    open do |session|
      style = Style::DEFAULT.fg(Color.indexed(3)).bg(Color.indexed(200))
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(cell.foreground).to eq palette(session, 3)
      expect(cell.background).to eq palette(session, 200)
      expect(session.shown(Color.indexed(200))).to eq palette(session, 200)
    end
  end

  it "keeps RGB exact on the probed Ghostty profile" do
    open do |session|
      expect(session.capabilities.includes?(TermBuf::Capability::TrueColor)).to be_true

      style = Style::DEFAULT.fg(Color.rgb(1, 2, 3))
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(session.shown(Color.rgb(1, 2, 3))).to eq TermBuf::Spec::Color.new(1, 2, 3)
    end
  end

  it "narrows RGB to the 256 colour palette without TrueColor" do
    open TermBuf::Capabilities::XTERM do |session|
      style = Style::DEFAULT.fg(Color.rgb(250, 10, 10)).bg(Color.rgb(10, 20, 200))
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(cell.foreground).to eq palette(session, Color.rgb(250, 10, 10).to_indexed256.index)
      expect(cell.foreground).not_to eq TermBuf::Spec::Color.new(250, 10, 10)
    end
  end

  it "turns a bright foreground into its base colour and bold without bright colours" do
    open TermBuf::Capabilities::ANSI do |session|
      style = Style::DEFAULT.fg(Color.indexed(9))
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(cell.look).to eq Look.new(foreground: palette(session, 1), bold: true)
      expect(session.shown(Color.indexed(9))).to eq palette(session, 1)
    end
  end

  it "follows a palette entry the application changed" do
    open TermBuf::Capabilities::MODERN.with(TermBuf::Capability::KittyColorStack) do |session|
      session.terminal.colors[1] = Color.rgb(0x12, 0x34, 0x56)
      style = Style::DEFAULT.fg(Color.indexed(1))
      cell = drawn session, style

      expect(cell.foreground).to eq TermBuf::Spec::Color.parse("#123456")
      expect(cell.look).to eq session.look(style)
      expect(session.shown(Color.indexed(1))).to eq TermBuf::Spec::Color.parse("#123456")
    end
  end

  it "keeps bold and faint together" do
    open do |session|
      style = Style::DEFAULT.bold.faint
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(cell.look).to eq Look.new(bold: true, faint: true)
    end
  end

  it "keeps the colours of a reversed cell where they were" do
    open do |session|
      style = Style::DEFAULT.fg(Color.indexed(1)).bg(Color.indexed(4)).reverse
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(cell.foreground).to eq palette(session, 1)
      expect(cell.inverse?).to be_true
    end
  end

  it "merges the blinks, maps the other flags, and drops what a cell cannot hold" do
    open TermBuf::Capabilities::MODERN.with(TermBuf::Capability::Superscript) do |session|
      style = Style::DEFAULT.blink(rapid: true).conceal.strike.italic
        .with(TermBuf::Attributes::Overline | TermBuf::Attributes::Superscript)
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(cell.look).to eq Look.new(blink: true, invisible: true,
        strikethrough: true, italic: true, overline: true)
    end
  end

  it "carries the underline style and colour" do
    open do |session|
      style = Style::DEFAULT.underlined(TermBuf::Underline::Curly, Color.indexed(2))
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(cell.look).to eq Look.new(underline: 3, underline_color: palette(session, 2))
    end
  end

  it "drops what the probed profile cannot do" do
    open do |session|
      style = Style::DEFAULT.blink
      cell = drawn session, style

      expect(cell.look).to eq session.look(style)
      expect(cell.blink?).to be_false
    end
  end

  it "raises when the text to find a cell by is not on the screen" do
    open do |session|
      expect { session.screen.cell_at "absent" }.to raise_error TermBuf::Spec::Screen::NotOnScreen
    end
  end

  it "names only the fields that differ from an unstyled cell" do
    look = Look.new(foreground: TermBuf::Spec::Color.parse("#cd0000"), underline: 1, bold: true)

    expect(look.inspect).to eq "Look(foreground: #cd0000, underline: 1, bold)"
    expect(Look.new.inspect).to eq "Look(default)"
  end
end
