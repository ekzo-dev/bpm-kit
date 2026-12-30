# bpm-bpmn-zeebe

Camunda 8 extension handlers for the `http://camunda.org/schema/zeebe/1.0` namespace.
The plugin also recognizes two Camunda Modeler execution platform attributes.
Static job types work with just this gem and its BPMN dependency.

```ruby
require "bpm/bpmn/zeebe"

engine = BPM::BPMN::Engine.build do |config|
  config.use BPM::BPMN::Zeebe
  config.service("echo", ->(variables, _headers) { { "echo" => variables["value"] } })
end
```

Run registered service tasks explicitly with the waiting execution's `run` method.
Applications can also supply task results via `signal`. The plugin does not connect to a
broker. For `calledDecision`, assign a decision provider to `config.decisions`.

Zeebe expressions and I/O mappings use the language registered for
`https://www.omg.org/spec/DMN/20191111/FEEL/`, independently of the default
language. Missing providers and unknown instructions fail during compilation.
To enable the bundled FEEL implementation, include `bpm-feel` in your bundle,
load `bpm/feel` and add `config.language BPM::FEEL, default: true` in the builder.
See the [combined example](../README.md#extension-registration).
