defmodule Xpressbus.Repo.Migrations.AddExtrasToTickets do
  use Ecto.Migration

  def change do
    alter table(:tickets) do
      add(:extras, :map, default: %{})
    end
  end
end
