# frozen_string_literal: true

require "bundler"
require "tmpdir"

# Install the actual package files offline. Each check starts in a fresh Ruby
# process with no Bundler checkout paths or project load paths.
checks = {
  "bpm-xpath" => <<~'RUBY',
    require "bpm/xpath"
    abort if defined?(BPM::BPMN) || defined?(BPM::FEEL)
    abort unless BPM::XPath.evaluate("sum($lines/n)", variables: {lines: [{n: 2}, {n: 3}]}) == 5
  RUBY
  "bpm-feel" => <<~'RUBY',
    require "bpm/feel"
    abort if defined?(ActiveSupport) || defined?(BPM::BPMN) || defined?(BPM::DMN) || defined?(Nokogiri)
    abort unless BPM::FEEL.evaluate("amount * 2", variables: { amount: 21 }) == 42
    abort unless BPM::FEEL::BFEEL.provider.compile("=42 + null").evaluate == 42
    abort unless BPM::FEEL.evaluate("{a: {n: round half up(5.5)}}...n") == [6]
    abort unless BPM::FEEL.evaluate("round half up(5.5)", version: "1.5").nil?
    abort if defined?(BPM::FEEL::Extensions::Camunda)
    abort unless BPM::FEEL.config.extensions.empty?
    require "bpm/feel/extensions/camunda"
    abort unless BPM::FEEL.evaluate('is blank("")').nil?
    abort unless BPM::FEEL.evaluate('is blank("")', language: :bfeel).nil?
    BPM::FEEL.configure { |config| config.use(BPM::FEEL::Extensions::Camunda) }
    abort unless BPM::FEEL.evaluate('is blank("")')
    abort unless BPM::FEEL.evaluate('trim("nr ") + 42', language: :bfeel) == "nr42"
    abort unless BPM::FEEL.evaluate('trim("nr ") + 42').nil?
  RUBY
  "bpm-dmn" => <<~'RUBY',
    require "bpm/dmn"
    abort if defined?(BPM::BPMN) || defined?(XmlHasher)
    engine = BPM::DMN::Engine.new { |config| config.use BPM::DMN::CamundaModeler }
    model = engine.compile(File.read("dmn/test/fixtures/files/dinner.dmn"))
    result = model.evaluate("dish_decision", variables: { season: "Spring", guests: 7 })
    abort unless result.fetch("dish") == "Steak"
    current = engine.compile(<<~XML)
      <definitions xmlns="https://www.omg.org/spec/DMN/20240513/MODEL/" name="Sample" namespace="urn:sample">
        <decision name="result" id="d">
          <literalExpression><text>number(5) + duration("P1Y").value</text></literalExpression>
        </decision>
      </definitions>
    XML
    abort unless current.evaluate("d") == 17
    business = engine.compile(<<~XML)
      <definitions xmlns="https://www.omg.org/spec/DMN/20240513/MODEL/" name="Sample" namespace="urn:sample"
                   expressionLanguage="https://www.omg.org/spec/DMN/20240513/B-FEEL/">
        <decision name="result" id="d">
          <literalExpression><text>sum([1, null, 2])</text></literalExpression>
        </decision>
      </definitions>
    XML
    warnings = []
    abort unless business.evaluate("d", warnings: warnings) == 3 && warnings.size == 1
    require_relative "dmn/test/tck/suite"
    equality = BPM::DMN::TCK::Suite.new("1.4", filter: "0068-feel-equality").run
    abort unless equality.any? && equality.all?(&:success?)
    { "0111-first" => 3, "0085-decision-services" => 20, "1159-prefix-imports-test-16" => 1 }.each do |filter, count|
      results = BPM::DMN::TCK::Suite.new("1.5", filter: filter).run
      abort unless results.size == count && results.all?(&:success?)
    end
  RUBY
  "bpm-bpmn" => <<~'RUBY',
    require "bpm/bpmn"
    abort unless BPM::BPMN::ItemDefinition.schema(<<~XSD, "urn:test")
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" targetNamespace="urn:test"/>
    XSD
    require_relative "examples/lookup"
    engine = BPM::BPMN::Engine.build { |config| config.language(Lookup::URI, Lookup) }
    model = engine.compile(File.read("examples/review.bpmn"))
    run = engine.start(model, variables: { order: { approved: false } })
    copy = engine.restore(model, execution_state: run.serialize)
    copy.waiting_tasks.first.signal
    abort unless copy.completed?
    abort if defined?(BPM::FEEL) || defined?(BPM::DMN) || defined?(BPM::BPMN::Zeebe)
  RUBY
  "bpm-bpmn-zeebe" => <<~'RUBY'
    require "bpm/bpmn/zeebe"
    abort if defined?(BPM::DMN) || defined?(BPM::FEEL)
    isolated = BPM::BPMN::Engine.build { |config| config.use BPM::BPMN::Zeebe }
    abort unless isolated.registry.languages.empty? && isolated.registry.decisions.nil?
    require "bpm/dmn"
    decisions = BPM::DMN::Engine.new { |config| config.use BPM::DMN::CamundaModeler }
    engine = BPM::BPMN::Engine.build do |config|
      config.use BPM::BPMN::Zeebe
      config.language BPM::FEEL, default: true
      config.language BPM::FEEL::BFEEL
      config.decisions = decisions
    end
    source = File.read("examples/review.bpmn").sub("urn:example:lookup", BPM::FEEL::BFEEL::URI)
    abort unless engine.start(source.sub("order.approved", "1 + null = 1")).completed?
    sources = %w[business_rule_task_test.bpmn dish.dmn].map { |file| File.read("test/fixtures/files/#{file}") }
    run = engine.context(sources).start(variables: { season: "Spring", guests: 7 })
    run.run_automated_tasks
    abort unless run.completed? && run.variables.dig("result", "dish") == "Steak"
  RUBY
}

paths = Dir["*/*.gemspec"].map { |path| File.join("pkg", Gem::Specification.load(path).file_name) }
Bundler.with_unbundled_env do
  Dir.mktmpdir("bpm-gems") do |dir|
    system(RbConfig.ruby, "-S", "gem", "install", "--local", "--ignore-dependencies",
      "--no-document", "--install-dir", dir, *paths, exception: true)
    env = { "GEM_PATH" => ([dir] + Gem.path).join(File::PATH_SEPARATOR), "GEM_HOME" => dir }
    checks.each do |name, source|
      verify = <<~RUBY
        abort "Global alias" if defined?(::BPMN) || defined?(::DMN) || defined?(::FEEL)
        spec = Gem.loaded_specs.fetch(#{name.inspect})
        abort "Unexpected gem at " + spec.full_gem_path unless File.identical?(spec.base_dir, ENV.fetch("GEM_HOME"))
        abort "Legacy implementation loaded" if %w[feel dmn bpmn xmlhasher].any? { |key| Gem.loaded_specs.key?(key) }
      RUBY
      system(env, RbConfig.ruby, "-e", source + verify, exception: true)
      puts "#{name} package passed"
    end
  end
end
