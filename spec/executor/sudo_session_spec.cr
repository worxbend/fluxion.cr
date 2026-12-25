require "../spec_helper"

private alias Refusal = Fluxion::Executor::SudoSession::Refusal

private def refusal_of(sudo : Fluxion::Executor::FakeSudo, interrupted : Bool = false) : Refusal?
  session = Fluxion::Executor::SudoSession.new(sudo, interrupted: -> { interrupted })
  session.acquire
  session.stop
  nil
rescue error : Fluxion::Executor::SudoSession::Unavailable
  error.refusal
end

describe Fluxion::Executor::SudoSession do
  it "asks for nothing when sudo already runs commands without a password" do
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: true, terminal: true)
    session = Fluxion::Executor::SudoSession.new(sudo)

    session.acquire
    session.stop

    sudo.asked.should eq([:ready])
    session.authenticated?.should be_false
  end

  it "has sudo ask on the terminal, once, and says why first" do
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true)
    announced = 0
    session = Fluxion::Executor::SudoSession.new(sudo, before_prompt: -> { announced += 1; nil })

    session.acquire
    session.stop

    announced.should eq(1)
    sudo.asked.count(:terminal).should eq(1)
    session.authenticated?.should be_true
  end

  it "prefers the terminal to an askpass helper when it has both" do
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true, askpass: true)
    refusal_of(sudo).should be_nil
    sudo.asked.should contain(:terminal)
    sudo.asked.should_not contain(:askpass)
  end

  it "uses the askpass helper when there is no terminal" do
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: false, askpass: true)
    refusal_of(sudo).should be_nil
    sudo.asked.should contain(:askpass)
  end

  it "refuses at once when a password is needed and nobody can be asked" do
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: false, askpass: false)
    refusal_of(sudo).should eq(Refusal::NoTerminal)
    # Nothing was attempted: no prompt on a terminal that is not there.
    sudo.asked.should eq([:ready])
  end

  it "reports a password sudo rejected" do
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true, accepts: false)
    refusal_of(sudo).should eq(Refusal::Rejected)
  end

  it "reports Ctrl-C at the prompt as a cancellation, not as a wrong password" do
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true, accepts: false)
    refusal_of(sudo, interrupted: true).should eq(Refusal::Cancelled)
  end

  it "notices a sudo that takes the password and keeps no session" do
    # sudoers `timestamp_timeout=0`: `sudo -v` succeeds and the next
    # `sudo -n` still wants a password.
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true, caches: false)
    refusal_of(sudo).should eq(Refusal::NotKept)
  end

  it "refuses when sudo is not installed" do
    refusal_of(Fluxion::Executor::FakeSudo.new(installed: false)).should eq(Refusal::NotInstalled)
  end

  it "explains every refusal in words a user can act on" do
    Refusal.each do |refusal|
      Fluxion::Executor::SudoSession.explain(refusal).should_not be_empty
    end
    Fluxion::Executor::SudoSession.explain(Refusal::NoTerminal).should contain("SUDO_ASKPASS")
    Fluxion::Executor::SudoSession.explain(Refusal::NotKept).should contain("timestamp_timeout")
  end

  describe "#refresh_interval" do
    it "renews well inside sudo's default five minutes" do
      session = Fluxion::Executor::SudoSession.new(Fluxion::Executor::FakeSudo.new)
      session.refresh_interval.should eq(60.seconds)
    end

    it "renews three times within a shorter timestamp_timeout" do
      sudo = Fluxion::Executor::FakeSudo.new(timestamp_timeout: 12.seconds)
      Fluxion::Executor::SudoSession.new(sudo).refresh_interval.should eq(4.seconds)
    end

    it "never spins faster than once a second" do
      sudo = Fluxion::Executor::FakeSudo.new(timestamp_timeout: 1.second)
      Fluxion::Executor::SudoSession.new(sudo).refresh_interval.should eq(1.second)
    end

    it "treats a negative timeout as a credential that never expires" do
      sudo = Fluxion::Executor::FakeSudo.new(timestamp_timeout: -1.minutes)
      Fluxion::Executor::SudoSession.new(sudo).refresh_interval.should eq(60.seconds)
    end
  end

  it "keeps renewing the credential until it is stopped" do
    sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true, timestamp_timeout: 3.seconds)
    session = Fluxion::Executor::SudoSession.new(sudo)

    session.acquire
    sleep 1.3.seconds
    renewed = sudo.asked.count(:refresh)
    session.stop
    sleep 1.3.seconds

    renewed.should eq(1)
    sudo.asked.count(:refresh).should eq(1)
    session.lost?.should be_false
  end
end

describe Fluxion::Executor::SystemSudo do
  it "reads timestamp_timeout out of sudo's own listing" do
    listing = "Matching Defaults entries for me on host:\n    secure_path=/usr/bin, timestamp_timeout=0.2\n"
    match = Fluxion::Executor::SystemSudo::TIMESTAMP_TIMEOUT.match!(listing)
    match[1].to_f.minutes.should eq(12.seconds)

    Fluxion::Executor::SystemSudo::TIMESTAMP_TIMEOUT.match!("timestamp_timeout=-1")[1].should eq("-1")
    Fluxion::Executor::SystemSudo::TIMESTAMP_TIMEOUT.match("secure_path=/usr/bin").should be_nil
  end

  it "takes the shortest lifetime listed, not the first" do
    # A global 15 minutes with a stricter entry for the user after it: the
    # last one wins in sudo, the first one used to win here, and the
    # credential was renewed too late to still be there.
    listing = "Matching Defaults entries for alice on host:\n" \
              "    timestamp_timeout=15, secure_path=/usr/bin, timestamp_timeout=0.5\n"
    Fluxion::Executor::SystemSudo.timestamp_timeout_in(listing).should eq(30.seconds)

    Fluxion::Executor::SystemSudo.timestamp_timeout_in("timestamp_timeout=0.5, timestamp_timeout=15").should eq(30.seconds)
  end

  it "reads `never expires` only when nothing shorter is listed" do
    Fluxion::Executor::SystemSudo.timestamp_timeout_in("timestamp_timeout=-1").should eq(-1.minutes)
    Fluxion::Executor::SystemSudo.timestamp_timeout_in("timestamp_timeout=-1, timestamp_timeout=5").should eq(5.minutes)
    Fluxion::Executor::SystemSudo.timestamp_timeout_in("secure_path=/usr/bin").should be_nil
  end
end
