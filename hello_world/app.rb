# required gems: 'ruby-openai', 'newrelic_rpm', 'json'
require 'json'
require 'ruby/openai'
require 'newrelic_rpm'

# --- Global Constants & Configuration ---
# These are defined outside the handler to be reused across invocations ("warm starts")
# This improves performance by not re-initializing the CLIENT on every request.

# IMPORTANT: Set GEMINI_API_KEY as an environment variable in your Lambda configuration.
CLIENT = OpenAI::Client.new(
  access_token: ENV.fetch('GEMINI_API_KEY'),
  uri_base: "https://generativelanguage.googleapis.com/v1beta/openai/"
)

# WARNING: AWS Lambda is stateless. This `RESPONSES` hash will be reset on every
# new "cold start" invocation. The '/feedback' endpoint will only work if called
# immediately after '/chat-completion' on the same "warm" instance.
# For production, use a database like DynamoDB to store trace_ids.
RESPONSES = {}

# --- Helper Methods ---
# (Moved from the Sinatra app)

def random_animal
  animals = ["dog", "cat", "frog", "bear", "lion", "hawk", "whale"]
  animals.sample
end

def generate_prompt(animal)
  "Suggest three names for an animal that is a superhero separated by commas.\n\n" \
  "Animal: Cat\n" \
  "Names: Captain Sharpclaw, Agent Fluffball, The Incredible Feline\n" \
  "Animal: Dog\n" \
  "Names: Ruff the Protector, Wonder Canine, Sir Barks-a-Lot\n" \
  "Animal: #{animal}\n" \
  "Names:"
end

# Define the token count callback procedure globally
TOKEN_COUNT_CALLBACK = proc { |_hash| rand(32..110) }

# --- Main Lambda Handler ---

# This is the single entry point for the Lambda function.
# API Gateway passes the request path in the 'event' object.
def lambda_handler(event:, context:)
  # The 'path' from the event object determines which code block to run.
  path = event['path']
  result_data = nil

  begin
    case path
    when '/embeddings'
      result_data = CLIENT.embeddings(
        parameters: {
          model: 'embedding-001', # NOTE: In your original code, it was gemini-embedding-001. The OpenAI gem may expect the shorter name. Adjust if needed.
          input: 'The food was delicious and the waiter...',
        }
      )

    when '/chat-completion'
      api_result = CLIENT.chat(
        parameters: {
          model: 'gemini-2.5-flash', 
          messages: [
            {"role": "system", "content": "You are a helpful assistant that uses Gemini."},
            {"role": "user", "content": "How are you?"}
          ],
          temperature: 0.7,
        }
      )
      trace_id = NewRelic::Agent::Tracer.current_trace_id
      RESPONSES['result_trace_id'] = trace_id if trace_id

      result_data = api_result

    when '/llm_custom_attributes'
      custom_attributes = {"llm.Pop": "Tart", 'llm.Pizza' => "Pie", "llm.Toaster" => "Strudel" }
      NewRelic::Agent.add_custom_attributes(custom_attributes)
      # We still make the API call to generate a span for the attributes to attach to.
      CLIENT.embeddings(
        parameters: {
          model: 'embedding-001',
          input: 'What dessert treat should I eat?',
        }
      )
      result_data = "Custom attributes added to embedding: #{custom_attributes}"

    when '/feedback'
      trace_id = RESPONSES['result_trace_id']
      if trace_id.nil?
        result_data = "Could not find a trace_id. Please call /chat-completion first. (Note: Due to Lambda's stateless nature, this must be done in the same 'warm' instance)."
      else
        rating = 1
        category = 'feedback-test'
        message = 'Good talk'
        metadata = { user: 'new' }

        NewRelic::Agent.record_llm_feedback_event(
            trace_id: trace_id,
            rating: rating,
            category: category,
            message: message,
            metadata: metadata
        )
        result_data = "Feedback recorded - trace_id: #{trace_id}, rating: #{rating}, category: #{category}, message: #{message}"
      end

    when '/token_count'
      NewRelic::Agent.set_llm_token_count_callback(TOKEN_COUNT_CALLBACK)
      # We call the proc just to show a sample value in the response.
      sample_token_count = TOKEN_COUNT_CALLBACK.call({})
      result_data = "set_llm_token_count_callback API called. A sample call would return: #{sample_token_count}"

    else # This handles the root path '/' and any other unknown paths
      result_data = { message: "Welcome! Please use one of the available endpoints: /embeddings, /chat-completion, /llm_custom_attributes, /feedback, /token_count" }
    end

    # A successful Lambda response for API Gateway must be a hash with
    # statusCode, headers, and a JSON string body.
    {
      statusCode: 200,
      headers: { 'Content-Type' => 'application/json' },
      body: { result: result_data }.to_json
    }

  rescue StandardError => e
    # It's good practice to handle errors and return a proper error response
    puts "Error: #{e.message}"
    puts "Backtrace: #{e.backtrace.join("\n")}"
    {
      statusCode: 500,
      headers: { 'Content-Type' => 'application/json' },
      body: { error: e.message }.to_json
    }
  end
end