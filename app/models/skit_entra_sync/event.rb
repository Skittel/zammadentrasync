# frozen_string_literal: true

# Changes of one user during a run.
class SkitEntraSync::Event < ApplicationModel
  belongs_to :run, class_name: 'SkitEntraSync::Run'

  store :data
end
