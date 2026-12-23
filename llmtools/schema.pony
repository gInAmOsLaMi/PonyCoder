use "collections"
use "json"

class val ToolParam
  """
  Describes a single input parameter in a tool's JSON Schema.
  """
  let name: String
  let param_type: String
  let description: String
  let required: Bool

  new val create(
    name': String,
    param_type': String,
    description': String,
    required': Bool = true)
  =>
    """
    Define a parameter with name, JSON Schema type (`"string"`, `"integer"`, `"boolean"`, etc.), description, and required flag.
    """
    name = name'
    param_type = param_type'
    description = description'
    required = required'

primitive ToolSchema
  """
  Builds standard JSON Schema `object` definitions from `ToolParam` lists.
  """
  fun build(params: ReadSeq[ToolParam] box): JSONObject =>
    """
    Construct a JSON Schema `{"type": "object", "properties": {...}, "required": [...]}` object.
    """
    var props = JSONObject
    var req = JSONArray

    for p in params.values() do
      let prop_def = JSONObject
        .update("type", p.param_type)
        .update("description", p.description)
      props = props.update(p.name, prop_def)
      if p.required then
        req = req.push(p.name)
      end
    end

    JSONObject
      .update("type", "object")
      .update("properties", props)
      .update("required", req)
